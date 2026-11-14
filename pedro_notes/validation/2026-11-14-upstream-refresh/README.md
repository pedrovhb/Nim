# Upstream refresh after the completed ownership investigation

The pasted continuation log ended before the earlier work had finished. A fresh
audit confirmed that the six ownership corrections, conditional-first-write and
constructor exception handling included, were already committed and validated.
The previous compiler and lab source, executables and receipts matched the saved
handoff exactly. This refresh addresses two upstream commits that appeared later.

## Upstream and merge

The live check on 14 November 2026 at 15:24 in America/Sao_Paulo returned
`c709609b7ed4924c5bcb8bc1e784f55485da554b`, two commits beyond the previously
checked `b27dcb4f70883978e984e427cc24b64eeb7c875f` base.

| Upstream commit | Change | Local verification scope |
| --- | --- | --- |
| `305cf159670a48144702280149749ae98b42b2b5` | Cache C compiler output in GitHub Actions through ccache | Workflow source review; GitHub-hosted CI was not run locally |
| `c709609b7ed4924c5bcb8bc1e784f55485da554b` | Relink when a different cache/build has overwritten the output executable | Incremental project/configuration and clean-versus-incremental regressions |

The clean `devel` branch fast-forwarded to the new upstream tip. Merge commit
`42ca97aa424151446aeb1e7b0d96fc6627613692` integrates it into `pedro/devel` without
conflicts. None of the four incoming paths overlaps the local correction series.
The local fixes keep their separate commits and defect documents.

The incremental-link correction records the output program's modification time
(including nanoseconds) and size after a successful link. If the next invocation
finds a different output, it removes that output so `nifmake` relinks while
retaining cached module products. The test replaces one entrypoint's executable
with another entrypoint's bytes and requires the correct executable to be restored.
The clean-versus-incremental test harness excludes only the changing stamp line
from the provenance comparison; no-op builds must still leave it untouched.

## Provenance and preserved results

[start.json](start.json) records the old fork/lab/compiler identities, both
upstream tips and the merge. Build and regression receipts are under
`integration/`. The prior ownership investigation remains intact under
[`../2026-11-14/`](../2026-11-14/); its 186 ARC passes and exact 96-lifetime plateau
remain historical results of their recorded compiler.

The lab's previous current build, lifecycle and typed-bridge results, session
JSON and lifetime/growth logs were copied to
`/bprojs/nim_vm_lab/results/fork/ownership-stage/` before refreshing current results.
The earlier Nim 2.4.1 and AST-cycle-only stages remain available as before.

The refresh uses the already ownership-corrected compiler as its bootstrap.
Its source change is incremental linking, not ownership lowering. The existing
native source fixture and both host metadata options are retained. The fixed-array
fixture creates its JSON report only after measurement and keeps normal ORC
generations enabled, with `GC_fullCollect` after each interpreter disposal.

## Rebuilt compiler and focused upstream tests

The installed `/bprojs/nim_repo/bin/nim` reports source merge commit
`42ca97aa424151446aeb1e7b0d96fc6627613692` and SHA256
`1d19f339f0a5116aa1dd9a5273ddac28015315024e3c7efccc6624e3b53e6f02`.
The [compiler receipt](integration/compiler-build.json) records the successful
build, the corrected bootstrap compiler, and identical before/after hashes for
all 541 tracked compiler/library/configuration source files.

| Focused regression | Result | Receipt |
| --- | --- | --- |
| `tests/compiler/ticprojectconfig.nim` | PASS, exit 0 | [Project/configuration and overwritten executable](integration/ticprojectconfig.json) |
| `tests/ic/tmeta_smoke.nim` | PASS, exit 0 | [Incremental metadata](integration/tmeta_smoke.json) |
| `tests/ic/tconfig_invalidation.nim` | PASS, exit 0 | [Configuration invalidation](integration/tconfig_invalidation.json) |

These runs used a rebuilt Testament containing the updated provenance comparison
and locally built `nifler`/`nifmake` from the existing pinned Nimony checkout,
commit `668edddcaa5651051e7683a38a04f31fba778f35`. Tool products and caches live
under ignored `pedro_notes/.build/upstream-refresh/`. The
[helper build](integration/nif-tools-build.json) and
[Testament build](integration/testament-build.json) receipts record exact
commands, hashes and output. On this Nix host, Testament uses the existing
OpenSSL library path recorded in each test receipt. User configuration was
isolated and skipped for the focused tests.

An initial tool-build command named the nonexistent `testament/tester.nim` and
failed before compilation. Its [receipt](integration/testament-build-wrong-entrypoint.json)
is retained; the corrected `testament/testament.nim` build succeeded. This was
a setup error, not a failing compiler regression. The full ARC category was not
rerun because the upstream delta does not alter the ownership corrections.

## Maintained lab integration

The existing `/bprojs/nim_repo/bin/nim --skipUserCfg fork` task completed at
15:34 in America/Sao_Paulo on 14 November 2026. It passed ten session experiments,
three disposal controls and the generated typed bridge assertions. Failed-call
disposal still releases 368 VM heap bytes to zero; borrowed native memory and
copied host values remain valid. The wrapper continues to work after runtime
policy replacement.

The [lab receipt](integration/lab-build.json) records the command, full output,
compiler identity, 48 unchanged lab source hashes, 12 selected compiler source
hashes and the aggregate digest of all 541 unchanged compiler, library and
configuration source files. All three host executable hashes are
identical to the previous successful ownership-stage build. The lab's separate
12-lifetime subprocesses finish at 334,336 occupied bytes for incremental
sessions and 334,272 for the facade. Their JSON-sample allocations are distinct
from the fixed-array measurement.

## Repeated lifetime measurement

The unchanged fixture in
[`../2026-11-14/integration/lifetimes.nim`](../2026-11-14/integration/lifetimes.nim)
passed again on the refreshed compiler. Its SHA256 is
`13719cc24ead8401359621182e88d37af89fe46cf4aa0c293918bcaf90b9b7b0`.
The compiled host is byte-identical to the prior ownership-corrected host,
SHA256 `afc9a9cbf9de9cf7a7eb3dfc2a67b6137fca906a0da17bd5449ce36c86f8fe27`.

| Observation | Native occupied bytes |
| --- | ---: |
| Before the first lifetime | 28,032 |
| After lifetime 1 | 326,352 |
| After lifetime 12 | 326,352 |
| After lifetime 24 | 326,352 |
| After lifetime 96 | 326,352 |
| Minimum and maximum across all 96 completed lifetimes | 326,352 |

The [97 raw observations](integration/final-96.json),
[summary](integration/final-summary.json), and
[build/run receipt](integration/final-build.json) record the full result.
The executable confirms ORC, both metadata options and normal generations.
The before/after 541-entry source-hash maps match the compiler-build receipt.
The two receipts use different aggregate digest serializations; the lifetime
receipt explains both conventions and compares each individual file.

The matched earlier fixture, already using disposal and AST cycle tracking,
occupied 44,415,232 bytes at lifetime 12 and 88,543,712 at lifetime 24. The refresh
preserves the ownership investigation's reduction without adding another
behavior patch. These are occupied-byte observations with explicit full
collection after each disposal, not RSS measurements or a claim about every
Nim program.

## Remaining boundaries

Disposal releases owned VM storage; it does not execute interpreted global
destructors. Entry cleanup restores frames and reclaims boundary arguments and
results, but an abrupt VM error can still bypass destructor code for an
interrupted interpreted local. The lab therefore treats runtime failures as
terminal and disposes the failed session. Retained native copies and borrowed
native buffers remain valid, while VM addresses, symbols and handles must not
be reused after disposal.

The compiler remains a local maintained fork. This refresh does not publish a
branch, issue or pull request. Its merge and validation bookkeeping remain
separate from all seventeen individual correction commits.
