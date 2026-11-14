# Runtime VM ownership continuation

This directory records the continuation of the runtime VM disposal investigation.
Timestamps and this directory use UTC; the work began on 13 November 2026 in
America/Sao_Paulo. The canonical checkout is `/bprojs/nim_repo`, branch
`pedro/devel`. A live upstream check still returned
`b27dcb4f70883978e984e427cc24b64eeb7c875f` (Nim 2.4.2), so no additional upstream
merge was needed. The exact starting state is in [continuation-start.json](continuation-start.json).

## Corrections, one per commit

Each correction contains its implementation, focused regression, and defect
document. This directory's later integration records do not combine source fixes.

| Commit | Correction | Detailed document |
| --- | --- | --- |
| `68372117e` | Keep ORC candidates deferred by generational pruning | [Pruned candidates](../../defects/orc-pruned-cycle-candidates.md) |
| `205b9ea94` | Optional comment ownership through AST nodes | [Owned comments](../../defects/ast-comment-ownership.md) |
| `801a11467` | Release an initialized result before explicit return replacement | [Result overwrite](../../defects/return-result-overwrite.md) |
| `155b4a90e` | Preserve older candidates during partial ORC collection | [Partial collection](../../defects/orc-partial-candidate-loss.md) |
| `bf8e97bab` | Require a sound absence-of-ownership proof for first-write elision | [First writes](../../defects/conditional-first-write.md) |
| `ca3cf214c` | Unwind owning fields staged by object-constructor assignment | [Constructor fields](../../defects/constructor-field-unwind.md) |

## Final memory result

The same fresh-process fixture now reaches an exact plateau. It creates an
interpreter, loads a 4,096-element sequence and exported counting routine,
verifies the result, destroys the interpreter, leaves its native scope, and
calls `GC_fullCollect`. Fixed-size arrays store observations; the JSON report is
allocated only after the complete run. Normal ORC generations remain enabled.

| Completed lifetimes | Earlier occupied bytes | Final occupied bytes |
| --- | ---: | ---: |
| 0 | 28,032 | 28,032 |
| 1 | 3,998,048 | 326,352 |
| 12 | 44,415,232 | 326,352 |
| 24 | 88,543,712 | 326,352 |
| 48 | Not run | 326,352 |
| 96 | Not run | 326,352 |

Every final observation from lifetime 1 through 96 is exactly 326,352 bytes.
The reduction at the matched twelfth lifetime is 99.27%. The earlier host already
used disposal and AST cycle tracking; the final host additionally uses owned
comments and the corrected native compiler/library. No 96-lifetime baseline was
run or extrapolated. These are native allocator occupied bytes, not RSS.

The workload uses the stated source and path and collects after each disposal.
It establishes the observed plateau for that fixture, not reclamation of every
possible workload or intentionally retained host reference.

- [Fixture source](integration/lifetimes.nim)
- [Baseline build](integration/baseline-build.json) and [25 baseline samples](integration/baseline-24.json)
- [Final build/run provenance](integration/final-build.json) and [97 final samples](integration/final-96.json)

## Final integration checks

The full ARC Testament category passes **186 tests, with zero failures and zero
skips** on the installed final compiler. The category includes the new return,
conditional-ownership, constructor-unwind and ORC candidate regressions, plus
existing Valgrind, stress collection, custom tracing, move/destructor ordering,
asynchronous, cursor and C++ controls. See [testament-arc.json](integration/testament-arc.json).

The lab's maintained-fork task builds all three native hosts and passes all ten
session experiments, three disposal controls, and the typed bridge assertions.
The failed-call control observes 368 VM heap bytes before disposal and zero
afterward. Its retained native value and borrowed-buffer controls also pass.
The original and intermediate lab results remain under their named stage paths.

The lab's 12-lifetime subprocess fixtures finish at 334,336 bytes for incremental
sessions and 334,272 bytes for the facade. They append JSON observations as they
run and therefore include reporting growth. The fixed-array comparison above
is the controlled plateau measurement. Full lab commands and hashes are in
[lab-build.json](integration/lab-build.json) and
`/bprojs/nim_vm_lab/results/fork/build.json`.

## Why the large residual existed

The earlier disposal work released raw VM regions, and AST cycle tracking made
otherwise excluded cycles collectible. The repeated-lifetime host still grew by
several megabytes per interpreter. Phase isolation showed that almost all of the
growth already occurred while `createInterpreter` compiled the system module;
user code and a VM routine call were unnecessary.

Valgrind found unreachable compiler AST graphs. A checkpoint taken immediately
after disposal and full collection, before module shutdown, confirmed the same
definite and indirect loss totals as process exit. Generated C then exposed a
general ARC/ORC compiler bug: an explicit return could overwrite an already-owned
`result` without releasing its old value. Existing AST-folding and path-resolution
code used that exact pattern. The scoped payload reproducer destroys 2 of 5
payloads before the correction and 5 of 5 afterward; the refc control releases all
five after collection.

The native comment table was a separate source of retention. The new opt-in stores
a nullable comment box on each node, so dropping a node can release its comment
without clearing another live node's comment. On the measured x86-64 layout this
adds one 8-byte pointer to each node; a box is allocated only for nonempty comments.

The two collector candidate defects are independently confirmed. Paired hosts
with and without ORC generations had the same bulk interpreter growth, so the
pruning bug is not presented as its primary cause. The partial-collection API had
no production compiler caller in the inspected source. Both still needed their
own focused repairs to make candidate preservation reliable.

The return regression expansion also exposed conditional first-write inference
and staged-constructor cleanup defects. Both reproduce with ordinary assignments,
so they are separate from the explicit-return shortcut. The staged owners need
volatile declarations under `setjmp`, because destructor injection creates them
after semantic volatility analysis has already run.

## Build provenance

The final compiler source behavior commit is
`ca3cf214ce698f088811d12e1fb640634467cc18`.
Its installed executable is `/bprojs/nim_repo/bin/nim`, SHA256
`be0bda25c1aed8a37ab63a315a647ab2e96f1ff6e269eaaed37b5a3b1e9f57b2`.
The executable's `--version` output reports that exact commit.

The [shared compiler build](metadata-roots/shared-compiler-build.json) produced
a compiler containing all six corrections. The [final self-build](integration/compiler-build.json)
then used that compiler to emit the installed compiler's own native code. This
second stage matters for ownership-lowering corrections. All 541 tracked files
under `compiler`, `lib`, and `config` have matching before/after tree digests:
`e0e797535ef7fe4acfad50d8f77ce81de59817df1b3c8e24ae138ed14f4701d0`.

This is a verified two-stage native self-build on Linux x86-64, not a complete
`koch boot` fixed-point or cross-platform CI claim. The previous canonical binary
is preserved as `bin/nim-before-retention-fixes`; the pristine upstream comparison
remains `bin/nim-upstream`.

## How to build a runtime embedding host

Use the corrected native compiler and matching compiler modules, with:

```text
--mm:orc -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments
```

These are options for the native host build. Passing them only as interpreted
source defines does not change native AST layout, tracing, or already-emitted
reference management. The normal compiler's comment layout and AST annotations
remain unchanged unless explicitly enabled in that build.

The lab applies these flags through its maintained-fork task:

```sh
cd /bprojs/nim_vm_lab
/bprojs/nim_repo/bin/nim --skipUserCfg fork
.build/fork/vm_lab session examples/live_policy.nim
.build/fork/vm_lab repl
```

Dispose the interpreter explicitly after execution has stopped. Borrowed host
buffers remain the host's responsibility; materialized copied host values remain
valid. VM addresses, symbols used for invocation, and live interpreter operations
cannot be used after disposal. The error-unwind repair restores call-boundary
frames and values but still cannot promise execution of every interrupted
interpreted-local destructor. The lab consequently treats runtime failures as
terminal for that session and disposes its storage.

## Evidence map

| Directory or file | Purpose |
| --- | --- |
| [collector-review/](collector-review/) | Generational-pruning reproduction, negative bulk-retention control, collector matrix and Valgrind |
| [comment-ownership/](comment-ownership/) | Node layout, comment value semantics, live-interpreter controls and allocation probes |
| [conditional-first-write/](conditional-first-write/) | Conditional and address-escape controls, all four exception/memory modes, unchanged diagnostics |
| [metadata-roots/](metadata-roots/) | Phase isolation, allocation checkpoint, return and staged-field defects, bootstrap compiler receipts |
| [return-review/](return-review/) | Independent custom-sink, aliasing and conditional ownership review |
| [integration/](integration/) | Final compiler build, partial-collection regression, fixed-array lifetime comparisons and lab/category runs |

Failed intermediate controls are retained with explicit names and provenance.
They include an obsolete inline-comment layout, an initially ambiguous refc root,
configuration-discovery failures, and the constructor fix before its required
`setjmp` volatile marking. They are not final-build results.
