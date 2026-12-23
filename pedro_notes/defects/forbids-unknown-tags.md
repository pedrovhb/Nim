# `.forbids` Effect Check Ignored Unknown Tags When `raises` Was Specified

## Symptom

A procedural type or declaration-concept requirement with `{.raises: [].}` (and
no `tags:` or `forbids:` constraint) was erroneously accepted as compatible with
a formal signature carrying `{.forbids: [Blocked].}`:

- `let f: proc () {.raises: [].} = taggedProc; let g: proc () {.raises: [], forbids: [Blocked].} = f`
  compiled without error, bypassing `.forbids`.
- For declaration concepts `AsyncExport` (`proc handle(...){.raises: [].}`) and
  `SyncExport` (`proc handle(...){.raises: [], forbids: [WasmBlockEffect].}`),
  `AsyncExport is SyncExport` evaluated to `true`.

## Root Cause

In `compiler/types.nim` (`compatibleEffects`), the `forbiddenEffects` branch
only checked `if 0 == real.len: return efTagsUnknown` before calling
`hasIncompatibleEffect(sn, real[tagEffects])`. When `actual` declared
`{.raises: [].}` without `tags:` or `forbids:`, `real.len` was `effectListLen`
(non-zero) while `real[tagEffects]` remained `nil` (meaning unknown/unconstrained
tags). `forbiddenEffect(sn, nil)` returned `(nil, nil)`, so `compatibleEffects`
reported `efCompat`.

## Fix

Guard `real[tagEffects].isNil` alongside `0 == real.len` in
`compiler/types.nim`:

```nim
if 0 == real.len or real[tagEffects].isNil:
  return efTagsUnknown
```

Concrete routines analyzed by `sempass2` have non-nil inferred `tagEffects`
(empty `nkArgList` when tag-free), and `.forbids`-annotated proc types receive
an empty `nkArgList` in `sempass2`, so only genuinely tag-unconstrained abstract
signatures return `efTagsUnknown`.

## Verification

- `tests/effects/tforbids_unknown_tags.nim`
- `tests/concepts/tconcept_decl_contracts.nim` (`NoRaise isnot ForbidsTagB`)
- Testament `effects` and `concepts` categories on rebuilt stage-2 `bin/nim-local`.
