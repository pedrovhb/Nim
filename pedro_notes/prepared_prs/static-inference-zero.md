# Prepared PR: guard zero divisors during static inference

## Branch and status

| Item | Value |
| --- | --- |
| Proposed title | Guard zero divisors during static parameter inference |
| Repository | `/bprojs/nim_repo` (`nim-lang/Nim`) |
| Branch | `fix/static-inference-zero-divisor` |
| Worktree | `/bprojs/nim_pr_worktrees/static-inference-zero` |
| Base | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` (`devel`) |
| Commit | `52af97631ff2308944153523a363d14bc0d9f513` |
| Local status | Committed; worktree clean; no push or upstream submission |
| Review | Independent Astra source/test review by `minimal_docs`; no blockers |

This is the narrowly bounded compiler candidate from [the original arithmetic investigation](../runtime_generics/static-equations.md). The implementation changes **three conditions** in `compiler/sigmatch.nim`; it does not change type representation, overload policy or the solver's successful inversion rules.

The branch contains only:

- `compiler/sigmatch.nim` — short-circuit zero guards before existing remainder/division operations.
- `tests/statictypes/tstaticinferencezero.nim` — three-mode rejection matrix for both multiplication operand positions and a zero inverse-division right-hand side.
- `tests/statictypes/tstaticinferencearithmetic.nim` — controls for rejected inference, explicit parameters, both nonzero multiplier positions, nondivisible equations and existing integer-division behavior.

No investigation notes or generated binaries are included in the commit. The explicit worktree authorization in this round is the basis for the isolated checkout.

## Why this is a small correctness fix

`inferStaticParam` reverses multiplication by first calculating `rhs mod factor`, and reverses a division with a literal numerator by calculating `numerator mod rhs`. Both calculations currently permit a zero divisor. The same divisor is then used for division.

The guards reject the affected inversion before either operation, then use the function's existing `false` return. Range inference consequently produces the existing **cannot infer the value of the static param** diagnostic. The guard executes before any recursive parameter binding in these branches.

This does not choose an arbitrary value for an underdetermined equation such as `Count * 0 = 0`, or add a new rule for an equation such as `5 div Count = 0`. Explicit parameters still work. Nonzero inversions are unchanged. The regression also preserves the solver's current choice of `Count = 4` for `Count div 2 = 2`; the patch therefore does not redefine inference as requiring a unique mathematical solution.

Blast radius is limited to the shared static arithmetic inverter's previously crashing zero-divisor paths. Existing accepted nonzero cases take the same operations as before. Signed-overflow checks, more complete integer-division reasoning, static range validation and canonicalization remain separate work.

## Validation

The authoritative final commands and complete outputs are in [validation-final.json](static-inference-zero/validation-final.json). [metadata.json](static-inference-zero/metadata.json) records the exact base/commit, changed source hashes and clean worktree; [build.json](static-inference-zero/build.json) records the compiler build command, binary hash, reused pinned dependencies and local test environment.

| Check | Baseline | Patched branch |
| --- | --- | --- |
| New rejection test, `-d:leftZero` | Testament failure: unhandled `DivByZeroDefect` | Testament pass: expected ordinary inference diagnostic |
| New rejection test, `-d:rightZero` | Testament failure: unhandled `DivByZeroDefect` | Testament pass: expected ordinary inference diagnostic |
| New rejection test, `-d:zeroQuotient` | Testament failure: unhandled `DivByZeroDefect` | Testament pass: expected ordinary inference diagnostic |
| New arithmetic controls | Original investigation established the accepted/rejected controls; the combined new test encounters the old crash | Pass |
| Entire `statictypes` category | Not rerun in this preparation round | **26 passed, 0 failed** |
| Entire `concepts` category | Not rerun in this preparation round | **56 passed, 0 failed** |
| `git diff --check` and staged whitespace check | — | Pass |

A rejection test passes when the compiler rejects its input with the specified diagnostic. The fixed compiler's exit status of 1 on those inputs is intentional; the old compiler's own unhandled exception is the baseline regression failure.

The compiler was directly built on Linux x86-64 from this worktree with the existing current compiler. This is not a full `koch boot` or full-suite/cross-platform validation. Its embedded version hash is the base revision because the build preceded the commit; the recorded binary and changed-source hashes identify the patched build.

The final diagnostic test uses explicit array ranges so errors point into the test file. Length-based syntax desugars through `pred` and originally pointed at `arithmetics.nim`, which caused a Testament expected-file mismatch. The original length forms remain in the controls. [validation.json](static-inference-zero/validation.json) retains development runs, including that corrected test-spec issue, a rejected temporary module filename and an initial missing local OpenSSL runtime path. These setup/development records are not claimed as final passing validation. Only the final matrix and categories above determine the result.

## Upstream overlap check

Public GitHub issue/PR searches were refreshed on 10 November 2026 and saved in [upstream-search.json](static-inference-zero/upstream-search.json). Queries covered `inferStaticParam`, static `DivByZeroDefect`, division by zero with inference, and zero with static parameters. The bounded results did not identify an exact existing zero-divisor repair. This is not a claim that no duplicate exists.

The relevant historical results were [#24005](https://github.com/nim-lang/Nim/pull/24005), which expanded static matching/inference, and the closed unmerged [#24086](https://github.com/nim-lang/Nim/pull/24086), which concerned unresolved range/type-instantiation behavior. Neither describes this three-guard repair. No issue-closing reference is proposed without an identified matching issue.

## Suggested PR description

```markdown
Inferring a static parameter from an array bound can terminate the compiler with
an unhandled `DivByZeroDefect`. For example:

    proc inferred[Count: static[int]](data: array[0..Count * 0, byte]): int = Count
    discard inferred([1'u8])

The same failure occurs with `0 * Count` and when trying to invert
`5 div Count = 0`.

Add zero guards before the three remainder/division operations in
`inferStaticParam`. These cases now use the existing inference-failure path and
report `cannot infer the value of the static param 'Count'`. Successful nonzero
inversions are unchanged, and explicit generic arguments still work.

Regression coverage includes all three crash paths, explicit parameters,
nonzero multipliers in both positions, nondivisible equations and the existing
representative chosen for integer-division inference.

Validation on Linux x86-64:

- The new rejection matrix fails in all three modes on
  `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` with the compiler exception and passes
  in all three modes with this change.
- Arithmetic controls pass.
- Testament `statictypes`: 26 passed.
- Testament `concepts`: 56 passed.
- `git diff --check` passes.

The compiler was built directly; a full bootstrap and full test suite were not
run.
```
