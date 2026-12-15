# Declaration concept signatures: modes, effects, and compatibility policy

**Status:** **FIXED** on `pedro/devel` in commit `6f38611ba0` (see [concept-decl-contracts.md](../defects/concept-decl-contracts.md) and regression test `tests/concepts/tconcept_decl_contracts.nim`). Concept-required directional mode modifiers (`var`, `sink`, `lent`, `owned`), `sink Self`/`lent Self` command syntax (`compiler/semexprs.nim::semConv`), explicit effect/purity contracts (`raises`, `noSideEffect`, `func`, `gcsafe`, `tags`, `forbids`), and concept-subset overload disambiguation are now enforced in `compiler/concepts.nim`, while unannotated concept slots preserve existing one-way compatibility (e.g. `tconceptsv2.nim` `RawWriter` and `seq`/`array` `[]` returning `var`/`lent`). Original November 10 investigation preserved below.

## Modes and writable results

The original [mode repro](repros/declaration-modes/repro.nim) prints:

```text
var requirement: true / true
value requirement: true / true
var return: true / true
assignment: true / false
modified: 99
```

The [procedure-type control](repros/declaration-modes/control.nim) distinguishes both mutable-input and borrowed-result signatures. The [sink repro](repros/declaration-sink/repro.nim) similarly shows both declarations matching both implementations, while procedure-type assignments distinguish `sink Token` from `Token`.

### Source cause

`compiler/concepts.nim::matchType` contains a directional rule for `tyVar`, `tySink`, `tyLent`, and `tyOwned`: a required modifier normally needs the same modifier on the implementation. However, `checkConstraint` is:

```nim
matchType(c, f, a, m) or matchType(c, a, f, m)
```

Both parameter matching in `matchSym` and non-void result matching in `matchReturnType` use that symmetric relation. The reverse comparison can strip modifiers via `ignorableForArgType`; `Self` handling also strips implementation modifiers when comparing the candidate type. The fallback therefore defeats the narrow one-way requirement.

This is not a C backend issue. The concept membership decision is already permissive in semantic analysis.

### What is mechanical, and what is conceptual?

A required writable result is the strongest concrete contract issue: a value-returning `slot` cannot support the assignment that a `var int` result suggests. The consumer still fails when instantiated; the repro does not demonstrate memory unsafety or a silently wrong executable.

Input-mode policy is less straightforward:

- A procedure accepting a value can often be called with a mutable argument.
- A sink requirement may mean an exact consuming signature, or merely that a call with a movable value is supported.
- Declaration concepts intentionally accept certain non-identical entities: a proc requirement can match templates, macros, funcs, methods, and converters; extra defaulted parameters are permitted.
- Exact procedure-type equality would discard those intentional capabilities.
- Parameter acceptance and return substitutability have different directions. They should not share a symmetric catch-all simply for convenience.

The new-style concept source links [RFC 168](https://github.com/nim-lang/RFCs/issues/168). The proposal deliberately uses permissive entity matching and does not aim to encode every detail of a callable's ABI. It is useful design context, not evidence that every proposed feature is implemented. In particular, its sortable example relies on a writable accessor, strengthening the practical relevance of return mode.

### Fix risks and likely scope

Do not remove the second `matchType` call globally without auditing why it exists: associated generic bindings can flow in either direction; implementations may be generic; `Self` occurs inside containers; array get/put magic has special cases; declaration subset comparison uses related code.

A focused approach would define explicit compatibility for parameter modes versus results, preserving generic binding while enforcing the chosen direction. Failed directional attempts must not leak inferred bindings into the alternative. The current layered binding table is part of correctness, not merely an optimization.

Suggested regression set:

- required/actual combinations of value, `var`, `lent`, and `sink`;
- input and result positions tested separately;
- an instantiated consumer that writes through the returned reference;
- move-only payloads, without equating source syntax with actual consumption;
- generic implementations and associated result types;
- allowed extra defaulted parameters;
- magic array `[]`/`[]=`, templates, and iterator requirements;
- declaration-to-declaration specificity after mode distinctions become meaningful.

A return-mode repair could be a small first PR if maintainers agree on the contract. Parameter/sink semantics can then be handled in a separately reviewed change if the policy is wider.

## Effects and func purity

The [effect repro](repros/declaration-effects/repro.nim) accepts both the clean and throwing/impure implementation for `raises: []`, `noSideEffect`, and `func` requirements. The [procedure-type control](repros/declaration-effects/control.nim) rejects the dirty implementation.

### Source cause

`matchSym` compares argument count, parameter types, return type, and extra default values. It does not compare the callable's effect list or relevant flags. `conceptMatchNode` sends both `nkProcDef` and `nkFuncDef` through the same broad symbol filter, with an explicit source TODO asking whether `noSideEffect` should be enforced for `func`.

The annotations are not necessarily lost during parsing: the matching path simply does not consult them. This is independent of the generic callback-helper scope failure described in [expression-binding.md](expression-binding.md).

### Fix risks and likely scope

For effects, ordinary substitutability is generally subset-based: an implementation allowed to raise fewer exceptions can satisfy a broader effect bound. Requiring identical effect lists would reject useful compatible implementations. Inferred effects may be unavailable until a generic body is instantiated; borrowed/forward/foreign declarations and delayed effects need defined treatment.

`func`, an explicit `noSideEffect` pragma, an explicit `raises` list, `gcsafe`, calling convention, and compiler tags are related but not synonymous contracts. The current report directly tests raises and purity. It does not prove that every other pragma is ignored or specify how every pragma should participate.

Use existing compiler effect compatibility machinery where its semantics fit, rather than duplicating a string/AST comparison. Determine what to do with templates/macros that satisfy a proc-shaped requirement but do not have ordinary procedure effects.

Keep effect checking separate from mode matching. Although both live near `matchSym`, their compatibility policy, timing, and tests differ. A deliberately documented unsupported annotation should be diagnosed or clearly scoped; silently accepting a meaningful-looking restriction is difficult for callers to reason about.

## Contribution framing

Present the minimal writable-return and explicit-effect examples first, then the source trace. Ask for confirmation of the parameter-mode policy with the exact truth table. Avoid proposing that all declaration concepts should become exact proc-type assignments, or that concept matching should guarantee arbitrary generic-body correctness. Neither follows from these repros.
