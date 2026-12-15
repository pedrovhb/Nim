# Static inference must reject zero denominators and signed arithmetic overflows

## Symptom and cause

While auditing `inferStaticParam` in `compiler/sigmatch.nim` (follow-up to
`static-inference-zero-divisor.md`), two additional defects were uncovered:

1. **Zero denominator in `mDivI`/`mDivU` (`Vec[N div 0]`):** The branch
   `elif lhs[2].kind == nkIntLit:` computed `lhs[2].intVal * rhs` (`0 * rhs == 0`)
   without checking `lhs[2].intVal != 0`, silently binding `N = 0` and accepting
   impossible matches like `Vec[N div 0]` against `Vec[4]`.
2. **Signed overflow and `SIGFPE` crash:** Computing `low(BiggestInt) mod -1`
   or `low(BiggestInt) div -1` (for example matching `Vec[N * -1]` against
   `Vec[low(int)]` or `Vec[low(int) div N]` against `Vec[-1]`) triggered a
   hardware `SIGFPE: Arithmetic error` in release compiler builds (`-d:release`).
   Likewise, unchecked `BiggestInt` addition, subtraction, multiplication, and
   unary negation silently wrapped around or raised `OverflowDefect` instead of
   failing inference cleanly.

## Repair

Added inline overflow-checked helpers (`checkedStaticAdd`, `checkedStaticSub`,
`checkedStaticMul`, `checkedStaticExactDiv`) in `compiler/sigmatch.nim` and
guarded `mDivI`/`mDivU`'s denominator branch with `lhs[2].intVal != 0` and
`mUnaryMinusI` with `rhs != low(BiggestInt)`. Out-of-range or zero-denominator
equations now return `false` and fall through to standard inference diagnostics.

## Regression and validation

- Added `tests/statictypes/tstaticinferenceoverflow.nim` covering `N div 0`,
  `N * -1` against `low(int)`, `low(int) div N` against `-1`, `N div (1 shl 60)`
  against `1 shl 20`, `-N` against `low(int)`, `N + high(int)` against `-1`,
  `N - high(int)` against `1`, and a valid `N div 2` control.
- Rebuilt `bin/nim` (`-d:release --mm:orc`) and passed the full `statictypes`
  Testament category (`bin/testament --nim:bin/nim --targets:c cat statictypes`).
