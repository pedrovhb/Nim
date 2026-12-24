# RFC W-1b: Multi-Concept Composition Hardening & `definedHook(T, procName)`

## Motivation

1. **Multiple-concept composition (`concept of A, B`)**:
   While `pedro/devel` already parses and flattens basic `concept of A, B` declarations, three composition gaps remained:
   - Multi-line inheritance lists (`concept of\n  A,\n  B`) and pragmas before `of` (`concept {.explain.} of A, B`) failed to parse as new-styled concepts.
   - Generic concept inheritance beyond 2 levels dropped outer type-parameter substitutions (`collectParentDefs` tracked only a single `outerInvocation`).
   - Concept-to-concept matching (`conceptsMatch`) discarded generic instantiation arguments (`Channel[int] is Source[string]` and `Channel[int] is Channel[string]` falsely matched).

2. **Silent-fallback trap in hook dispatch (`definedHook`)**:
   Generic libraries (such as `nimjax/core/pytree.nim`) dispatch optional user-defined hooks via:
   ```nim
   when compiles(customTreeFlatten(x, leaves)):
     customTreeFlatten(x, leaves)
   else:
     # generic reflection fallback
   ```
   If a user writes `customTreeFlatten` for `MyLayer` with a typo in its generic body or a mismatched secondary parameter type, `compiles(...)` silently evaluates to `false` and falls back to generic reflection without reporting the bug.

## Design

### 1. Multi-Concept Composition Hardening
- `compiler/parser.nim`: accept `tkCurlyDotLe` alongside `tkOf` on the same line as `concept` for new-styled concept headers (`concept {.pragma.} of A, B`), and allow optional indentation (`optInd`) after `of` and `,` in `nkOfInherit`.
- `compiler/concepts.nim`:
  - Replace single `outerInvocation` in `collectParentDefs` with an invocation chain (`outerInvocations: seq[PType]`) applied from innermost to outermost so arbitrary-depth generic concept composition substitutes cleanly.
  - Extend `conceptsMatch` with `fInv` and `aInv` so generic concept-to-concept checks (`Channel[int] is Source[int]` vs `Channel[int] isnot Source[string]`) substitute generic arguments before comparing signatures.

### 2. `system.definedHook(T, hook)` Compiler Magic (`mDefinedHook`)
- Signature in `lib/system/compilation.nim`:
  ```nim
  proc definedHook*(T: untyped; hook: untyped): bool {.magic: "DefinedHook", noSideEffect, compileTime.}
  ```
- Semantics (`compiler/semexprs.nim: semDefinedHook`):
  - Resolves `T` (accepting a type `MyType`, `typedesc[MyType]`, or a value expression `x`).
  - Collects candidate routine overloads named `hook` from current scopes, imports, and—when `{.experimental: "typeBoundOps".}` is active—type-bound operations on `T` (`addTypeBoundSyms`), as well as qualified `module.hook` lookups.
  - Checks whether any candidate's first parameter matches `T` via `typeRel` (`{isEqual, isGeneric, isSubtype}` after stripping `var`/`sink`/`lent`/`owned`/`alias`), **without** instantiating or typechecking the candidate's body or secondary parameters.
  - Rejects implicit numeric widening (`isIntConv`), converters (`isConvertible`), and unconstrained `untyped`/`typed` templates/macros.
- Generic `when` integration (`compiler/semgnrc.nim`):
  - Adds `mDefinedHook` to `mixinContext` so `hook` need not be declared in the generic's defining module.
  - Inside `when definedHook(T, hook): ...`, automatically seeds `hook` into `ctx.conceptOps` for that branch so `typeBoundOps` resolves cross-module user hooks without boilerplate `mixin hook`.

## Verification
- `tests/concepts/tconcept_multi_of.nim` (new): multi-line `concept of`, pragma before `of`, overload priority, 3-level generic concept chains, generic concept-to-concept positive & negative discrimination.
- `tests/concepts/tdefined_hook.nim` + `mdefined_hook_lib.nim` + `mdefined_hook_user.nim` (new): local/cross-module `typeBoundOps` hooks, `var`/`sink`/`typedesc`/generic/concept/inheritance/distinct checks, and negative tests proving broken generic bodies, mismatched secondary args, and broken templates emit real compile errors instead of falling back.
- Full `testament --nim:bin/nim_dev --targets:c cat concepts` (58/58 PASS) and `cat sandwich` (15/15 PASS).
