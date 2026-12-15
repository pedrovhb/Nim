# Expression concepts retain a previous candidate's cached layout

## Symptom and cause

Old-style expression concepts (`tyUserTypeClass`) create a single shared
`candidateTypeSlot` of kind `tyAlias` in `compiler/semtypes.nim::semTypeClass`
and bind concept dummy parameters (`x`, `type T`, `var x`, etc.) to that alias
or modifier wrappers around it. During matching,
`compiler/sigmatch.nim::matchUserTypeClass` mutated `typeClass[0][0]` in place
and ran `semTryExpr` over `body.copyTree`, which shared all `PType` and `PSym`
objects with the template body.

When a concept evaluated `sizeof(x)`, `alignof(x)`, `sizeof(T)`, or composite
wrappers such as `sizeof(tuple[first: typeof(x), second: typeof(x)])`,
`sizeof(array[2, typeof(x)])`, or `sizeof(Pair[typeof(x)])`, `computeSizeAlign`
cached `size`, `align`, and `paddingAtEnd` on the shared `candidateTypeSlot`
and wrapper types—and generic instantiations like `Pair[typeof(x)]` cached
instances keyed on `candidateTypeSlot`'s invariant `ItemId`. Subsequent
candidate checks inherited the first candidate's cached layout metadata, making
concept membership depend on evaluation order.

## Repair

In `compiler/sigmatch.nim::matchUserTypeClass`, instantiate a fresh
per-match `freshSlot` (`copyType` of `candidateSlot` with a fresh `ItemId`,
`freshSlot[0] = a`, and uncomputed layout fields `szUncomputedSize` / `0`) and
clone the concept body via `cloneConceptBody` + `cloneSlotType`, remapping any
symbol or type reachable from the body that references `candidateSlot` to fresh
per-match copies. Because each match receives an isolated `ItemId` and
uncomputed layout metadata, neither `computeSizeAlign` caches nor generic
instance caches (`Pair[typeof(x)]`) nor nested concept matches can contaminate
one another.

## Regression and validation

- Added `tests/concepts/tconcept_layout_cache.nim` (`targets: "c cpp"`) covering
  forward/reverse/alternating `sizeof` and `alignof` orders, `concept type T`,
  `concept var x`, `tuple`/`array`/generic-object (`Pair[typeof(x)]`) wrappers,
  and nested concept checks.
- Rebuilt `bin/nim` (`-d:release --mm:orc`) and validated:
  - `bin/testament --nim:bin/nim r tests/concepts/tconcept_layout_cache.nim` (C and C++ PASS)
  - `bin/testament --nim:bin/nim --targets:c cat concepts` (full category PASS, 0 failures)

## Remaining limitation

When an expression concept declares an explicit `var` dummy (`concept var x`),
the compiler retains a `tyVar` wrapper around the candidate slot (see
[`pedro_notes/concepts/semantics-and-docs.md`](../concepts/semantics-and-docs.md)).
As a result, `sizeof(x)` inside `concept var x` evaluates `sizeof(tyVar)` (the
target pointer size, e.g. `8` bytes on 64-bit targets) rather than the
dereferenced value size. Use `sizeof(typeof(x))` to inspect the candidate
value's size inside a `concept var x` body (or use `concept x` when an explicit
`var` dummy wrapper is not needed).
