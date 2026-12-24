# IC lost imported term rewrites

## Reproducer and result

The [regression](../../tests/compiler/tictermrewrite.nim) exports a rewrite macro that replaces `x + x` with `x * 3`.
For `x = 2`, classic compilation at `c948a9c0e63c187420e06ab5d7c7502036ced909` printed 6.
Even a clean incremental build printed 4.
Changing the multiplier to 4 should produce 8, yet the old incremental build continued to print 4.

## Cause and change

`importer.addUnnamedIt` imports rewrite registrations from the module interface.
The NIF loader reconstructs converters and pure enums, but the replay log has no corresponding entry for rewrite patterns.
Resolving the exported macro by name does not activate an unnamed pattern.

The existing syntax preflight now chooses one semantic graph for source-level template and macro patterns.
The standard library contains a conditional rewrite under `defined(nimTrMacros)`.
Selecting whole-program mode for every syntactic pattern would route even ordinary programs away from IC.
The preflight evaluates simple `defined` conditions using the dependency scanner's three-valued logic.
The eligibility record belongs to the effective configuration, while the raw source digest and parsed input remain shared.
When patterns only become visible after a semantic worker has started, `semPattern` rejects them explicitly.
This avoids using a partial interface or evaluating the source twice.

## Validation and scope

`mise run build` produced byte-identical release stages and passed the smoke test.
Testament passed `tictermrewrite`, `ticcompiletimewrites`, `ticprojectconfig` and all seven `trmacros` cases.
The regression checks disabled, enabled and disabled-again configurations in one cache, verifies a modular build for the disabled case, and exercises a changed macro, disabled patterns and a template rewrite.
A separate probe with a macro emitting a pattern via `parseStmt` was rejected twice with an explicit `--ic:off` diagnostic.
Unknown conditional expressions can conservatively select whole-program compilation.
