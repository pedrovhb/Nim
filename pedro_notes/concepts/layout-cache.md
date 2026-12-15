# Expression concepts retain a previous candidate's layout

**Status:** **FIXED** on `pedro/devel` in commit `7989659fc3` (see [`pedro_notes/defects/concept-layout-cache.md`](../defects/concept-layout-cache.md) and `tests/concepts/tconcept_layout_cache.nim`). Per-match candidate slot isolation eliminates cross-match `sizeof`/`alignof` and wrapper cache contamination across `concept x`, `concept type T`, `tuple`, `array`, and generic-object (`Pair[typeof(x)]`) forms.

**Remaining open quirk (`concept var x; sizeof(x)`):** In an expression concept with an explicit `var` dummy (`type SmallVar = concept var x; sizeof(x) <= 8`), the retained `tyVar` wrapper causes `sizeof(x)` to evaluate `sizeof(tyVar)` (target pointer size, e.g. `8` bytes on 64-bit) rather than the dereferenced value's size (so a 16-byte `array[2, int]` still matches `<= 8`). **Workaround:** write `sizeof(typeof(x))` (or use `concept x` when a `var` dummy wrapper is not required).

Original November 10 diagnosis preserved below: Covers the original `sizeof-predicate` report and newly demonstrated alignment and composite-type variants. Both tested revisions behave the same.

## Reduced observation

[sizeof_order.nim](repros/investigation/sizeof_order.nim) uses `Tiny = array[2, int]`, `Large = array[20, int]`, and a concept requiring `sizeof(x) <= 32`. The concrete sizes are 16 and 160 on this target.

| First tested type | First result | Second tested type | Second result |
|---|---:|---|---:|
| Tiny | true | Large | **true** |
| Large (`-d:largeFirst`) | false | Tiny | **false** |

The same requirement is therefore both over-permissive and over-restrictive, depending on previous matching. A lone large-first check rejects Large correctly. This rules out the broad interpretation that all boolean predicates or all `sizeof` expressions are ignored.

[alignof_order.nim](repros/investigation/alignof_order.nim) checks byte alignment against `array[3, byte]` and `array[3, uint64]`. Concrete alignments are 1 and 8. Byte-first produces true/true; `-d:wordFirst` produces false/false.

[layout_wrapper_cache.nim](repros/investigation/layout_wrapper_cache.nim) demonstrates the same order dependence for:

- ordinary `concept x; sizeof(x)`;
- `-d:typeWrapper`: `concept type T; sizeof(T)`;
- `-d:tupleWrapper`: `sizeof(tuple[first: typeof(x), second: typeof(x)])`.

Add `-d:largeFirst` to any of those forms to reverse the matching order. The tuple bound is 64, corresponding to two elements of the original 32-byte bound. These variants matter because fixing only the immediate alias's cached size would not establish that dependent wrappers are safe.

The original [repro](repros/sizeof-predicate/repro.nim) and [variants](repros/sizeof-predicate/variants.nim) also retain the successful square/element-type controls, literal-false rejection, constant/static-assert forms, and runtime-length rejection.

## Source chain

All paths here refer to `a6e1c7d`.

1. `compiler/semtypes.nim::semTypeClass` creates one `candidateTypeSlot` of kind `tyAlias`, initially pointing at the error type. Concept dummy variables/types refer to it.
2. `compiler/sigmatch.nim::matchUserTypeClass` changes `typeClass[0][0]` to the candidate before checking the copied body, then restores the previous child in its defer block. It does not reset or restore layout metadata.
3. `compiler/semexprs.nim::semSizeof` calls `foldSizeOf`.
4. `compiler/sizealignoffsetimpl.nim::computeSizeAlign` caches `size`, `align`, and `paddingAtEnd` on the type. Its early return accepts an already computed size and alignment. The `tyAlias`, `tyTypeDesc`, and other wrapper branches copy layout values from their children.
5. `compiler/ast.nim::[]=(PType, ...)` changes the child pointer without invalidating derived layout fields.
6. `compiler/ast.nim::copyTree` deep-copies nodes but shares `typ` and symbol references. Copying the concept body therefore does not isolate its mutable type graph.

Taken together, the first candidate computes metadata on a reused alias/wrapper graph; later candidates replace its child while retaining that metadata. The source explains the order reversal and alignment observations. This is a source diagnosis, not an instrumented trace of every cache entry and not a proof that a particular patch is sufficient.

## Correctness and fix considerations

The desired invariant is local: a concept match must inspect the current candidate, independent of prior matches or failed alternatives. It should not need a language-design change.

A tempting patch is to clear `candidateTypeSlot.size`. That is insufficient as a justified fix:

- Size and alignment are jointly cached; one may already be known independently. `computeSizeAlign` has explicit preservation logic for those cases.
- `paddingAtEnd` is derived too. The C++ layout path uses padding when accounting for base-class layout.
- Typedescs and derived composites have their own layout-cache fields in the source. The added controls establish that these forms are affected, but do not locate an independently persistent composite cache: a fresh wrapper consulting the stale shared alias can also explain their outputs. Their cache lifetime must be audited rather than inferred from the black-box results alone.
- Failed matches must not poison later alternatives.
- Nested matching temporarily replaces the candidate again; restoration must restore a coherent graph, not just a child pointer.
- Copied syntax still shares types and symbols. An apparently fresh AST is not evidence of fresh layout state.

Two directions are worth evaluating in an implementation round:

1. Instantiate a fresh candidate-dependent type graph per match, replacing references in the copied body. This gives a clearer ownership boundary, but may have wider effects on associated types, recursive concepts, compile-time cost, and shared symbol identity.
2. Precisely invalidate/save/restore candidate-dependent layout caches while preserving intentional concept bindings. This may be smaller, but requires finding dependent wrappers and proving restoration under nesting/failure.

Changing the generic `PType` child setter to clear caches globally would have a very broad compiler impact and would not automatically invalidate parent/dependent types. It should not be the first assumed repair.

This investigation does **not** establish that ordinary immutable type aliases have broken caches, nor that every compiler cache is contaminated. The demonstrated defect needs a reused alias whose referent changes. Other derived properties should be audited specifically where that same mutable graph is reused; blanket cache invalidation claims would outrun the evidence.

## Regression and PR scope

One layout-isolation PR should include both matching orders, repeated alternating candidates, size and alignment, named typedescs, the tuple form, failed-match then success, and nested concept matching. Include separately imported candidates if that changes symbol reuse. The existing `tests/concepts/templatesinconcepts.nim` and `tests/concepts/tconcepts.nim` check `sizeof(x) is int`; type correctness alone does not catch a stale numeric result.

Run the targeted suite on C and C++ once a repair exists, with a platform-independent layout pair where possible. ARC/ORC need not change the language contract, but target layout and cross-compilation matter. Avoid bundling effects, generic inference, or an expression-concept redesign into this fix.
