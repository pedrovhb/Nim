# Pedro's Nim fork

This is the canonical compiler checkout for our Nim work:
`/bprojs/nim_repo`, branch **`pedro/devel`**. The remote **`upstream`** points to
[`nim-lang/Nim`](https://github.com/nim-lang/Nim). The local `devel` branch tracks
that remote and contains no local patches.

## Upstream base

On 13 November 2026 the upstream branch was fetched and fast-forwarded from
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` to
**`b27dcb4f70883978e984e427cc24b64eeb7c875f`**, tag **`v2.4.2`**.
That is 12 upstream commits. The maintained branch starts at this base and
assembles the earlier individually prepared patches with their defect documents.
The original branches remain available as historical contribution preparations.

This is a local maintained fork. No personal GitHub remote has been created and
no issue, pull request, comment, or branch has been published by this work.

## Defects and history

Each local behavior fix must occupy one commit containing its implementation,
focused regression, and a document under [`pedro_notes/defects/`](pedro_notes/defects/).
The document states the original symptom, expected behavior, source-level cause,
precise repair, executed validation, and remaining limitations. Documentation
corrections likewise remain separate by subject. Bookkeeping and lab integration
commits do not mix in compiler behavior changes.

The original November 10 research is preserved under
[`pedro_notes/`](pedro_notes/README.md), including its reproducers and raw results.
Those reports describe their stated historical baselines. The original fix
branches and commit IDs are catalogued in
[`pedro_notes/prepared_prs/README.md`](pedro_notes/prepared_prs/README.md).
Nimble's offline-index fix belongs to the separate Nimble repository and is not
part of this compiler patch series.

The runtime VM experiments live in `/bprojs/nim_vm_lab`. Their original clean
Nim 2.4.1 baseline remains available in `/bprojs/nim_agent_guides/resources/nim`.
New comparison results should record the exact source commit and host executable.

## Updating upstream

Work from this checkout. Check for unrelated changes first, then fetch and merge:

```sh
git fetch upstream --prune --tags
git switch devel
git merge --ff-only upstream/devel
git switch pedro/devel
git merge devel
```

Resolve and verify any real conflicts before committing the merge. Preserve the
individual local fix commits rather than squashing the patch series. If upstream
has independently fixed a defect, establish that with its regression and record
the upstream resolution before retiring our patch. A future upstream merge may
have its own integration commit; that does not combine unrelated fixes.

## Executable and rebuilding

The canonical executable is **`/bprojs/nim_repo/bin/nim`**. It is a release
Nim 2.4.2 compiler built from the maintained source, with this checkout's matching
standard library and normal configuration discovery. The clean upstream
comparison executable is `bin/nim-upstream`. Build products are ignored.

From the checkout, rebuild with an existing compatible compiler:

```sh
bin/nim c -d:release --skipUserCfg --skipParentCfg --noNimblePath \
  --parallelBuild:8 --lib:lib \
  --nimcache:pedro_notes/.build/fork/patched-cache \
  --out:bin/nim-next compiler/nim.nim
mv bin/nim-next bin/nim
bin/nim --version
```

The current checkout reuses its existing `dist/checksums` and `dist/nimony`
dependency links, matching the pinned revisions in `koch.nim`. Their canonical
sources remain in the guide toolchain. This build is a direct self-hosted build;
it is not a complete `koch boot` fixed-point or cross-platform CI claim.
The exact source, compiler hashes, and command are recorded in
[`compiler-build.json`](pedro_notes/validation/2026-11-13/compiler-build.json).

## One correction per commit

| Local commit | Correction | Defect document |
| --- | --- | --- |
| `05e27153f` | Guard zero inverse divisors in static inference | [Static inference](pedro_notes/defects/static-inference-zero-divisor.md) |
| `e96d0f0c9` | Forward VM process working directory and stdin | [Process arguments](pedro_notes/defects/vm-execcmdex-strings.md) |
| `d5f08fd42` | Destroy pending ARC/ORC channel messages | [Channel destruction](pedro_notes/defects/channel-pending-destruction.md) |
| `a82ab89f1` | Correct import search precedence documentation | [Import search](pedro_notes/defects/import-search-order.md) |
| `c42a620dd` | Correct concept subset specificity documentation | [Concept specificity](pedro_notes/defects/concept-subset-specificity.md) |
| `915b73def` | Clarify completeStruct ABI checks | [ABI documentation](pedro_notes/defects/complete-struct-abi.md) |
| `dd3689c4b` | Resolve imported VM globals to native storage | [Imported globals](pedro_notes/defects/vm-imported-global-shadow.md) |
| `5d1461bd6` | Dispose owned VM regions and invalidate interpreter aliases | [Interpreter disposal](pedro_notes/defects/vm-interpreter-disposal.md) |
| `e3d758c58` | Account consistently for aligned large VM allocations | [Heap accounting](pedro_notes/defects/vm-heap-accounting.md) |
| `80461a807` | Restore VM entry frames and owned values after failures | [Execution unwind](pedro_notes/defects/vm-execution-unwind.md) |
| `385e8c573` | Opt in to cycle collection for four AST metadata types | [Metadata cycles](pedro_notes/defects/vm-metadata-cycle-retention.md) |

The first six commits preserve the earlier prepared changes, each with a focused
defect note. `047bd0a72` separately preserves the original research and establishes
fork conventions. Subsequent validation/index commits contain no bundled
implementation correction. The [full defect index](pedro_notes/defects/README.md)
also records open findings.

## Validation and supported scope

The current integration rechecked the three earlier implementation defects
against pristine Nim 2.4.2 and the maintained compiler/library. It also reran
channel C/C++ × ARC/ORC ownership checks, the GC-safety regression, selected
existing channel tests, and the three documentation controls. The corrected
manual renders. The [integration validation report](pedro_notes/validation/2026-11-13/prepared-fixes.md)
distinguishes the clean compiler, patched library, and integrated compiler runs.

Five affected upstream Testament categories passed with **354 passes, zero
failures, and two declared skips**: compiler API 7, static types 26, concepts 56,
macros 118, VM 147. This category run used the recorded intermediate compiler;
the strengthened final boxed-value regression and the allocator accounting
correction have separate focused validation. See the exact receipts rather than
treating all measurements as if they used one unchanging binary.

New ownership regressions cover plain and libffi imported globals, allocator
size classes, ORC/refc interpreter disposal, ORC/refc execution failure cleanup,
partial argument conversion, large boxed arguments/results, native callback
reentry, macro handles, and continuation after an interactive diagnostic.

For runtime embedding, use explicit disposal after the host is finished with an
interpreter. Disposal frees owned VM storage and leaves borrowed host memory
alone. It does not execute interpreted global destructor hooks. The entry-unwind
fix reclaims call-boundary values and restores frames; arbitrary interrupted
locals, retained exceptions, and cyclic VM references still have the documented
limits. Compiler metadata retention is measured separately from VM regions.

Embedding hosts can use `--mm:orc -d:nimCompilerCycleTracking` to remove the
acyclic assumption from four compiler metadata types. The regression proves
that unreachable symbol/type/node cycles become collectible while retained
values and comments remain valid. In the twelve-lifetime workload, native
occupied memory falls from about 86.5 MB with raw-region disposal alone to
44.4 MB with this option. It remains a partial correction: the process-global
comment table and additional ORC retention are documented open findings. The
normal compiler build keeps the original annotations unless explicitly opted in.

## Runtime lab

The maintained-fork workflow is:

```sh
cd /bprojs/nim_vm_lab
/bprojs/nim_repo/bin/nim --skipUserCfg fork
.build/fork/vm_lab session examples/live_policy.nim
.build/fork/vm_lab repl
```

The task selects this source tree and matching stdlib, builds native runtime
hosts with `-d:nimCompilerCycleTracking`, and records fresh results under
`results/fork/`. It exercises incremental source, policy replacement, disposal,
and a generated typed bridge (`bindVm`) for copied scalar/sequence/tuple/object
values. The bridge rejects unsupported signatures before invoking script code;
its detailed contract is in the lab's `docs/typed-bridge.md`. The original experiment
results remain historical evidence for the pinned Nim 2.4.1 baseline. The native
host accepts new source at runtime; the compiler binary is used to build that
host, not for each subsequent script submission.
