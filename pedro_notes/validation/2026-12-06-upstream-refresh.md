# Upstream refresh through afe528410

Local `devel` advanced 47 upstream commits from `142437fc7` to `afe5284103f490255cca9449dd62acbaedcec134`.
Merge `7ace25d32129fb399a149d72eb227e591e8e0009` integrates that revision into `pedro/devel`.
The compiler still reports Nim 2.4.3. The Nimony and checksums pins in `koch.nim` are unchanged.

## Return assignment

Upstream `9ab990ebf` (#26852) and fork commit `801a11467` both removed the unconditional `IsReturn` shortcut in `genSink`.
Only the explanatory comment conflicted in `compiler/injectdestructors.nim`.
The merge takes upstream's hunk and keeps the fork's independent constructor-field cleanup and its tests.

A separate Nix build used pristine upstream source at `afe528410`, the dependency revisions from `koch.nim`, and a bootstrap compiled from the Nim 2.4.2 release's generated C.
That upstream compiler passed the fork's `tests/arc/treturn_result_overwrite.nim` on C and C++ with both ARC and ORC.

## Merged compiler

The previous fork compiler built stage one, which built the stage-two release compiler with ORC.
Testament ran against that stage-two candidate from the resolved tree:

| Check | Result |
| --- | --- |
| `cat arc` with `--megatest:off` | 203 passed, zero failures and skips |
| `r tests/compilerapi/tvmimportedglobals.nim` | Passed |
| `r tests/ic/tmeta_smoke.nim`, with freshly built `nifler` and `nifmake` | Passed |

The ARC category includes upstream `t26845`, the fork's return-overwrite and conditional first-write tests, constructor unwind with both exception backends, and both ORC candidate regressions.
After committing the merge, the rebuilt canonical `bin/nim` reported `7ace25d32` and passed `treturn_result_overwrite` under ARC and ORC.
Its SHA256 is `a1e7234536a4462fb817ecfa0ada86862d7dbf329a0c8be6b5d57604e0879223`.
These results cover native Linux x86-64 and the backends declared by the individual tests.
The full Testament suite and the external VM lab were outside this refresh.
