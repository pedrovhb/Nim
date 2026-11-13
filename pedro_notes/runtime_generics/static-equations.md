# NIM-GENERIC-002: inverse static arithmetic performs division by zero

## Result

The original `array[Count * 0 + 1, byte]` inference case terminates both compilers
with their own unhandled `DivByZeroDefect`. The normally configured current
compiler behaves identically. Explicitly providing `Count = 7` compiles.

[`repros/static_equations.nim`](repros/static_equations.nim) adds the symmetric
operand position, a sibling division branch and controls. Run the common command
in [README](README.md) with that source and the switches below:

| Switches | Equation presented by the array bound | Actual result |
| --- | --- | --- |
| None | `Count * 0 = 0` | Unhandled `DivByZeroDefect`. |
| `-d:leftZero` | `0 * Count = 0` | Unhandled `DivByZeroDefect`. |
| `-d:numeratorDivision` | `5 div Count = 0` | Unhandled `DivByZeroDefect`. |
| `-d:explicitParameter` | `Count = 7` supplied explicitly | Runs and prints `7`. |
| `-d:nonzeroFactor` | `Count * 2 = 6` | Infers `3` and runs. |
| `-d:nonzeroFactor -d:nondivisible` | `Count * 2 = 3` | Ordinary “cannot infer” diagnostic. |
| `-d:knownDivisor` | `Count div 2 = 2` | Chooses `4` and runs. |

The extra `+ 1` in each array length makes the one-element array expose an
inferred upper bound of zero; it is not the source of the crash. The compiler
fails during matching, before a backend program could execute a division.

## Causal code path

At the requested revision,
[`compiler/sigmatch.nim`, `inferStaticsInRange`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/sigmatch.nim)
reduces an array-range matching problem to a static expression and integer
right-hand side. It delegates to `inferStaticParam`.

`inferStaticParam` is a small recursive arithmetic inverter. Its multiplication
branch recognizes a literal operand and evaluates `rhs mod factor`, then
`rhs div factor`, without excluding zero. Both literal positions have that
operation. Its division branch with a literal numerator similarly evaluates
`numerator mod rhs` and `numerator div rhs`, without excluding `rhs == 0`.
The `mAddI` branch first subtracts the literal part, exposing the zero right-hand
side in these repros. The inspected code is identical in the guide baseline.

When the function returns false, `inferStaticsInRange` already has a normal
`failureToInferStaticParam` path. The nondivisible control exercises that path.
Therefore a narrow guard can reject these non-invertible cases without inventing
a new solver or inventing a value for `Count`.

## Mechanical defect versus solver semantics

The crash is a confirmed mechanical compiler defect. The original equation does
not determine `Count`, and the compiler is entitled to refuse inference. It
should not crash while trying to divide by its zero multiplier.

Do not generalize that statement into “Nim accepts only uniquely solvable
equations.” The executed known-divisor control chooses `Count = 4` for
`Count div 2 = 2`, although `Count = 5` also satisfies the equation. The current
solver selects a representative in some lossy integer operations. The
`5 div Count = 0` sibling case likewise has valid solutions, but none is obtained
by simply reversing it as `5 div 0`.

Whether inference should require uniqueness, choose a representative, search a
range or validate candidate solutions more extensively is a separate semantic
discussion. The safe crash fix need only decline inference in the unhandled
zero cases; explicit parameters already work.

## Fix considerations and blast radius

**Narrow implementation scope:** zero guards in the two multiplication-literal
branches and the numerator-division branch, followed by the existing failure
path. Check the neighboring signed and unsigned magic cases because each branch
handles both kinds. No AST or public API redesign appears necessary for that
limited repair.

Regression risks and follow-up boundaries:

- A guard must reject zero before the remainder operation, not only before the
  subsequent division. Guard both multiplication operand positions.
- Preserve nonzero divisible and nondivisible cases and explicit generic calls.
  Include cases nested under addition/subtraction to exercise actual range
  inference rather than directly testing an internal helper in isolation.
- Preserve the existing overload-matching/binding discipline. Failing a
  candidate must not leave a newly inferred parameter attached to another
  candidate or matched concept. The narrow zero guards should happen before
  those mutations.
- Arithmetic overflow, signed minimum divided by -1, negative division and
  shifts are nearby audit subjects. This round did not execute those cases and
  does not claim them as additional defects. A fix should avoid silently
  expanding into an arithmetic-solver rewrite.
- Do not “solve” multiplication by zero by binding an arbitrary default. That
  would turn a compiler exception into a new language-level inference rule and
  could change overload selection.
- The crash path is shared by generic signatures and other static matching,
  including concept-associated static expressions. A targeted compiler-suite
  run for static types and concepts is appropriate after a patch, beyond the
  focused repros executed here.

## Suggested PR

One crash-hardening PR covering zero multipliers and zero inverse-division
right-hand sides, with rejection tests that assert an ordinary inference error
and explicitly exclude compiler-exception output. Keep any proposal for
uniqueness, interval reasoning, overflow handling or broader algebraic inference
in a separate design discussion/PR. The existing `tests/statictypes/` area is the
natural regression home. No compiler source was edited in this round.
