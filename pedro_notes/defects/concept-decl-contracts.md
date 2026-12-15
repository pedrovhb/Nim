# Declaration concepts: directional mode modifiers, `sink`/`lent Self`, and effect contracts

## Symptom

Declaration-style concepts silently accepted implementations that violated
explicitly declared mode modifiers and effect or purity contracts, while
rejecting valid `sink Self` / `lent Self` declarations:

1. `proc slot(x: var Self): var int`, `proc touch(x: var Self)`,
   `proc borrow(x: Self): lent int`, and `proc accept(x: Self; t: sink Token)`
   accepted plain value implementations (`int`, `Value`, `Token`).
2. `proc consume(x: sink Self)` and `proc borrowSelf(x: Self): lent Self`
   failed to match even matching `sink Good` / `lent Good` implementations
   (returning `false` for both matching and non-matching types), while bracket
   syntax `sink[Self]` / `lent[Self]` constructed the intended `tySink`/`tyLent`
   around `Self`.
3. `proc act(x: Self): int {.raises: [].}`,
   `proc act(x: Self): int {.noSideEffect.}`, `func act(x: Self): int`,
   `{.gcsafe.}`, `{.tags: [...].}`, and `{.forbids: [...].}` were ignored during
   declaration-concept matching, accepting throwing or impure candidates.

## Root cause

1. **`compiler/concepts.nim::checkConstraint`**:
   `matchType` enforces that mode modifiers required by the concept (`tyVar`,
   `tySink`, `tyLent`, `tyOwned`) must also be present on the candidate (except
   the `mArrPut` magic case). However, `checkConstraint` evaluated
   `matchType(c, f, a, m) or matchType(c, a, f, m)` directly. When the forward
   check failed because the candidate lacked a required modifier, the reversed
   fallback stripped the concept's modifier via `ignorableForArgType` and
   accepted the mismatch anyway. Failed forward attempts also did not roll back
   intermediate `m.bindings` layers before trying the reverse direction.
2. **`compiler/semexprs.nim::semConv`**:
   Command-syntax `sink T` and `lent T` route through `semTypeExpr` -> `semConv`,
   which computed `semTypeNode(c, n[1], nil).skipTypes({tyTypeDesc})`. Because
   declaration-concept `Self` is an unresolved `tyTypeDesc(tyEmpty)` with
   `tfUnresolved` / `tfPacked`, unconditionally skipping `tyTypeDesc` unwrapped
   `Self` to `tyEmpty`, producing `tySink(tyEmpty)` / `tyLent(tyEmpty)`.
3. **`compiler/concepts.nim::matchSym` and `cmpConceptDefs`**:
   Neither routine inspected the concept declaration's `tfNoSideEffect`,
   `tfThread` (`gcsafe`), or `nkEffectList` (`raises`, `tags`, `forbids`) even
   though `semConceptDecl` already attaches those flags and effect specs via
   `semProcAux`.

## Fix

- **`compiler/concepts.nim`**:
  - In `checkConstraint`, enforce required mode modifiers
    (`{tyVar, tySink, tyLent, tyOwned}`) before any reverse fallback: when the
    concept formal carries a modifier, the candidate must carry the same
    modifier (preserving the `mArrPut` + `tyVar` magic case), and matching
    recursively checks the unwrapped element types. Wrap each directional attempt
    in a `LayeredIdTable` layer and restore `savedBindings` on failure (likewise
    in `matchSym` and `cmpConceptDefs`).
  - Add `hasEffectListSpec` and `matchEffects` reusing `types.compatibleEffects`,
    `tfNoSideEffect`, and `tfThread` (`optThreadAnalysis`). Unannotated concept
    declarations impose no effect checks and continue to accept templates,
    macros, and arbitrary procedures. When a concept declaration specifies
    `func`, `{.noSideEffect.}`, `{.gcsafe.}`, `{.raises.}`, `{.tags.}`, or
    `{.forbids.}`, enforce subset-compatible effects and reject templates/macros
    lacking static effect guarantees.
  - Apply `matchEffects` and `nkProcDef`/`nkFuncDef` compatibility in
    `cmpConceptDefs` (and handle `f.isSelf and a.isSelf` in `matchType`) so
    concept-to-concept subset ordering and overload disambiguation respect both
    mode and effect contracts.
- **`compiler/semexprs.nim`**:
  - In `semConv`'s `tySink` / `tyLent` / `owned` branch, only strip `tyTypeDesc`
    when `tfUnresolved notin baseType.flags` (matching `semAnyRef`), preserving
    `Self` inside `sink Self`, `lent Self`, and `owned Self`.

## Verification

- Added `tests/concepts/tconcept_decl_contracts.nim` covering directional
  `var`/`sink`/`lent` parameter and return contracts, `sink Self` and
  `lent Self`, generic implementations, non-leakage across failed overloads,
  magic array/seq `[]`/`[]=`, `raises` subset/inheritance, `noSideEffect`,
  `func`, `gcsafe`, `tags`, `forbids`, templates, and concept-subset overload
  disambiguation.
- Verified all `pedro_notes/concepts/repros/declaration-*` reproducers and the
  full `concepts` Testament category (`--targets:c`).
