# Upstream refresh to Nim 2.4.3 development head

## Upstream and merge

On 29 November 2026 `upstream/devel` was fetched at `142437fc7e24ea65f8973e07811c7bc91c9a4c0d`,
64 commits beyond the previous base `c709609b7ed4924c5bcb8bc1e784f55485da554b`.
Upstream's version is now 2.4.3.
The clean `devel` branch was fast-forwarded and merged into `pedro/devel` as `f09c55203e02caa65eed75d541ca77c05087340d`.

Eight files were changed on both sides.
Six merged without conflicts: `changelog.md`, `compiler/injectdestructors.nim`, `compiler/options.nim`, `compiler/vmdeps.nim`, `doc/manual.md` and `doc/nimc.md`.
Two conflicted because upstream had fixed the same defect in the same lines.

| File | Local commit | Upstream commit | Resolution |
| --- | --- | --- | --- |
| `compiler/lambdalifting.nim` | `3a9e11389` | `220ab6e67` (#26805) | Upstream's code; local fix retired. See [nested iterator capture](../../defects/nested-iterator-capture.md) |
| `compiler/sempass2.nim` | `bf8e97bab` | `a3e9c672d` (#26725) | Upstream's `written` tracking plus the local field-write, address and `new` cases. See [first-write proof](../../defects/conditional-first-write.md) |

## Which local corrections upstream still lacks

Before merging, a compiler was built from clean upstream `142437fc7` and run against the 23 test files the fork adds.
The source was a `git archive` export in a temporary directory, with Nimony at upstream's new pin.

- `tests/iter/tnestediteratorcapture.nim` passed in all six combinations.
  This is the only local correction upstream has made redundant.
- The other 22 files failed.
  Sixteen fail on the behavior they cover.
  Six do not compile against upstream because they use fork-only API: `tvmdestroy`, `tvmheapaccounting`, `tvmcommentownership`, `tinterpreterexpressions`, `tnimeval_processes` and `tsourceprovider`.
- In the other direction, the pre-merge maintained compiler (`243cb93e…`, source `9d28346b0`) passed upstream's `tests/arc/t26725.nim` and `tests/closure/t26805.nim`.

## Nimony dependency

Upstream moved `NimonyStableCommit` from `668edddcaa5651051e7683a38a04f31fba778f35` to `95afaa04c950bca65dd34054e39aba68956b14ff`.
`dist/nimony` was a symbolic link to the guide toolchain's pinned source.
It is now an independent clone at the new pin, so the guide toolchain is unchanged.
`dist/checksums` still links to the guide toolchain; its pin did not change.

## Rebuilt compiler

The two-stage build from `FORK.md` was run from merge commit `f09c55203`, bootstrapped by the previous installed compiler.

| Executable | SHA256 |
| --- | --- |
| `bin/nim-before-2.4.3-refresh` (previous, source `9d28346b0`) | `243cb93e51b7fa349e12a76ac33edec0a583c5e461bbf297003c904195925147` |
| `bin/nim-stage1` | `4a67edab457da8471364043405f2eedaaccaa8d596a90369aea5034971eb2abe` |
| `bin/nim` (stage 2, installed) | `417578df8a73b6c747bfd53474b7bdde3de3cff6c82fb19878522f6dae28ae36` |

`bin/nim --version` reports Nim 2.4.3 and git hash `f09c55203e02caa65eed75d541ca77c05087340d`.

## Tests on the merged tree

Testament was built from the merged tree.
The category runs used `--colors:off --backendLogging:off --megatest:off`, with OpenSSL 3.6.5 and Boehm GC 8.2.12 on `LD_LIBRARY_PATH` and Valgrind 3.26.0 and Node.js 24.22.2 on `PATH`.
They ran on a stage-2 compiler built from the resolved working tree before the merge was committed; the committed sources are identical.

| Category | Passed | Skipped | Failed |
| --- | --- | --- | --- |
| `arc` | 193 | 0 | 0 |
| `closure` | 37 | 1 | 0 |
| `iter` | 103 | 3 | 0 |
| `destructor` | 12 | 0 | 0 |
| `init` | 15 | 0 | 0 |
| `statictypes` | 26 | 0 | 0 |

`destructor` and `init` ran with Testament's default megatest setting.
A first attempt at the other four categories without native Node and Valgrind produced only JavaScript-runner failures and an aborted `arc` run; those results are superseded by the table.

Focused runs of the fork's 23 added test files, upstream's `t26725.nim` and `t26805.nim`, and `tests/init/tproveinit.nim` and `tlet.nim`:
23 files pass every matrix entry.
Four `tests/compilerapi` files fail Testament's output comparison only:
`tinterpreterexpressions.nim`, `tinterpreterospaths.nim`, `tnimeval_processes.nim` and `tvmexpressionresult.nim`.
Each prints its expected success line, but the embedded compiler's progress dots on standard error precede it in Testament's combined capture.
The same dots are present in the pre-merge logs under [`../2026-11-16-embedding/logs/`](../2026-11-16-embedding/logs/), so this predates the merge; those tests were validated then by direct execution.
It is not corrected here.

After installation, the installed compiler reran `tconditional_first_write`, `t26725`, `tnestediteratorcapture`, `t26805`, `tindirectcaptureinference`, `tconstructor_field_unwind` and `treturn_result_overwrite`; all matrix entries passed.

## Not run

- The complete test suite, `koch boot`, and other platforms.
- The `compilerapi`, `vm`, `macros`, `concepts` and `parallel` categories as whole categories.
- The runtime lab workflow in `/bprojs/nim_vm_lab` and its 96-lifetime measurement.

Raw logs are in the ignored `pedro_notes/.build/upstream-refresh-2026-11-29/`: `cat-*.log` and `focused-*.log` for the merged tree, `clean-upstream/` for the pre-merge comparison.
