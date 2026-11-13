# NIM-VM-CONV-001 — object toLit and VM input conversion disagree

## Reproduction and classification

The [original object literal reproducer](repros/object_to_lit.nim) builds a host `Record(count: 7)`, converts it with exported `compiler/vmconv.toLit`, and passes it to an interpreted procedure with the corresponding record type.

Both source/compiler pairs were tested: original `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` and requested `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. The host compiles; its execution reports:

```text
Error: VM: cannot store object field of kind nkExprColonExpr
```

The `-d:namedFieldControl` control changes only construction of the input tree: it resolves the interpreted field's symbol and uses it as the named key. It returns `7`.

Exact commands and logs: [baseline failure](results/baseline-object-literal.json), [baseline control](results/baseline-object-field-control.json), [current failure](results/current-object-literal.json), [current control](results/current-object-field-control.json).

This is a confirmed representation mismatch between exported compiler helpers. It is not an absence of VM object support. The desired universal host-to-script type-mapping API remains a separate design question.

## Source explanation

`compiler/vmconv.nim::toLit` constructs an `nkObjConstr`, reserves its first child with `nkEmpty`, then emits one `nkExprColonExpr` per field. Its key is `k.toLit`; `k` comes from native `fieldPairs` as a string, so the key becomes an `nkStrLit`.

`compiler/vmvalue.nim::storeObject` accepts a named field only when the outer node is `nkExprColonExpr` **and its key is `nkSym` or `nkIdent`**. The string key fails that conjunction. The diagnostic prints the outer node kind, which is why the message appears to reject a colon expression even though colon expressions are the expected outer form.

For a field symbol with a valid owner, `storeObject` uses its position. For identifiers or ownerless field symbols, it resolves the field name through the destination record, including base-class traversal, then stores values using the destination layout and active variant branch.

The successful control follows an existing convention: `vmconv.toTimeLit` already resolves fields with `lookupInRecord` and constructs `newSymNode` keys. `vmvalue.loadObject/loadFields` likewise returns symbol-keyed fields when reading objects back out of the VM.

## Fix options and hidden coupling

The mismatch is small, but manufacturing an identifier in an arbitrary fresh cache is not a correct generic repair. `compiler/idents.nim` allocates identifier IDs within an `IdentCache`; equality compares those IDs, and `lookupInRecord` relies on this identity. A fresh unrelated cache can yield the wrong IDs or collide with unrelated names.

Plausible designs are:

- Add a context/cache-aware conversion overload and construct valid identifier keys from the interpreter's cache. Recursively propagate that context through nested tuples, sequences, refs and objects.
- Add a destination-type-aware conversion overload and resolve actual field symbols, following `toTimeLit`. This can validate host/script schema agreement but makes the input contract more explicit.
- Teach the receiving boundary to resolve string keys against its own context. That would preserve the existing helper's representation, but requires deliberately accepting an additional AST form and deciding how name matching works. Do not bypass the destination type's active-field and layout logic.

There is no reason to make arbitrary native and interpreted objects layout-compatible by copying their bytes. The working boundary is a value-tree conversion, and the destination type supplies the VM layout.

## Blast radius and correctness cases

`vmvalue.storeValue` is a central boundary used by compile-time constants, static values, VM procedure arguments and macro evaluation. Broadening its accepted object ASTs therefore affects more than the embedding helper. Conversely, changing the exported `toLit` signature may affect compiler clients and existing callback code; an overload can keep already supported scalar/tuple/sequence conversions stable.

The single-field control does not prove:

- Correct inherited-field ownership and positions across different host/script hierarchies.
- Variant discriminants and only the active overlapping branch.
- Style-insensitive identifier matching, imported/member aliases, or duplicate/unknown keys.
- Nested objects and refs; `toLit` currently recurses through these values.
- Generic or distinct wrappers, or host/schema differences such as field ordering and field types.

The current generic helper also lacks some other value classes. Expanding it into a universal serializer would be a different project. The initial PR should fix the demonstrated object-key contract and clearly delimit supported forms.

## Suggested PR division and tests

One focused conversion PR with failure/control tests, separate from global replacement and FFI memory. If a cache-aware or typed overload is chosen, document its ownership/context requirement and migrate relevant internal object call sites within the same coherent change. A separate diagnostic improvement may report the rejected key kind rather than only `nkExprColonExpr`; it should not substitute for fixing interoperability.

A useful regression suite runs real `execProc/callRoutine` round trips, not only AST snapshots. Start with the one-field failure, then nested records, inherited fields, a variant object, and invalid field names. Include two independent interpreter caches to catch accidental global/fresh-cache identifier assumptions. This round ran the original failure and resolved-symbol controls; the larger matrix is proposed for a subsequent fix.

