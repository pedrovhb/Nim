# Static inference must reject zero divisors without crashing

## Symptom and cause

Inferring an integer static parameter from `0 * Count`, `Count * 0`, or an
integer-division equation whose inferred quotient is zero can raise a compiler
`DivByZeroDefect`. These equations are underdetermined or cannot be inverted by
the existing inference algorithm. `inferStaticParam` in
`compiler/sigmatch.nim` nevertheless evaluates a remainder with a zero divisor
while deciding whether a candidate solution is exact.

The fix guards the three remainder operations with a nonzero check and falls
through to the existing diagnostic: `cannot infer the value of the static param
'Count'`. It preserves explicit static arguments and the existing policy for
nonzero arithmetic inference, including the chosen representative for lossy
integer division.

## Original change and reproduction

Original commit: `52af97631ff2308944153523a363d14bc0d9f513` on
`fix/static-inference-zero-divisor`, based on
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. This change modifies
`compiler/sigmatch.nim` and adds two focused upstream-style tests:

- `tests/statictypes/tstaticinferencezero.nim`: expected rejection with
  `-d:leftZero`, `-d:rightZero`, and `-d:zeroQuotient`.
- `tests/statictypes/tstaticinferencearithmetic.nim`: runnable controls for
  explicit arguments, nonzero arithmetic and existing rejection behavior.

Use the compiler under test to compile each rejection mode and to compile/run
the arithmetic control. With Testament, run both files; its test metadata
supplies the three rejection modes. The regression is a diagnostic check:
nonzero exit alone is insufficient because the original compiler also exits
nonzero, but with an internal exception.

## Validation record

Historical validation on **2026-11-10**, at the original base and prepared
commit: all three baseline cases crashed; the patched compiler issued the
intended diagnostic. Arithmetic controls passed. The complete `statictypes`
category passed **26/26** and `concepts` passed **56/56**. The compiler was built
directly from source; a bootstrap or full suite was not run.

Current integration target: upstream `b27dcb4f7` (Nim 2.4.2), inspected on
**2026-11-13**. Latest baseline and integrated-fork validation is **pending**;
the historical counts above are not results for this newer revision.

## Evidence

- [Original proposed change and review](../prepared_prs/static-inference-zero.md)
- [Exact historic commands and results](../prepared_prs/static-inference-zero/validation-final.json)
- [Compiler build provenance](../prepared_prs/static-inference-zero/build.json)
- [Initial arithmetic investigation](../runtime_generics/static-equations.md)
