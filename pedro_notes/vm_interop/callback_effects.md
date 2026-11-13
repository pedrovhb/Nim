# NIM-VM-API-001 — string callback accessor loses GC-safety through an indirect hook

## Confirmed compatibility failure

The [original reproducer](repros/vm_callback_gcsafe.nim) installs a callback through `nimeval.implementRoutine`. A callback using `getString` fails to type-check; changing only the accessor to `getInt` succeeds.

This was rerun with the original compiler/source pair `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` and requested pair `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`, with ORC and threads enabled. Results: [baseline string](results/baseline-callback-string.json), [baseline integer](results/baseline-callback-integer.json), [current string](results/current-callback-string.json), [current integer](results/current-callback-integer.json).

The decisive diagnostic chain is:

```text
loadSym is not GC-safe as it calls nodeCommentWriter
typ is not GC-safe as it calls loadSym
last is not GC-safe as it calls typ
skipTypes is not GC-safe as it calls last
getString is not GC-safe as it calls skipTypes
:anonymous is not GC-safe as it calls getString
```

This establishes an API/effect incompatibility. It does not establish a concurrent memory race or that arbitrary interpreter contexts are safe to use across threads.

## Deeper source trace

`compiler/nimeval.nim::implementRoutine` requires `proc (VmArgs) {.closure, gcsafe.}`. It forwards that callback to `vmdef.registerCallback`; the stored `VmCallback` type is only `{.closure.}`.

`compiler/vmhooks.nim::getString` examines the formal parameter type with `skipTypes` to select the string or cstring memory representation. `getInt` reads a scalar VM slot directly and does not enter this type-inspection path.

Type inspection in `compiler/ast.nim` can lazily load partial types/symbols through `ast2nif`. The `ast2nif.loadSym` path restores a serialized documentation comment by invoking the indirect `nodeCommentWriter` hook. In `compiler/astdef.nim`, both comment hook variables are declared as `nimcall` procedures without a `gcsafe` effect. That loses the concrete implementation's effect information at the indirect-call boundary.

The checked-in assignments are in `compiler/ast.nim`. The writer delegates to `comment=`, whose side table is `gconfig.comments`; `gconfig` is explicitly `threadvar`. The reader delegates to `comment`. The lazy-loading `program` context is also declared `threadvar`. These facts make a narrowly scoped hook-effect repair plausible; they are not a proof of complete interpreter thread safety.

## Controls that isolate the cause

Three additional controls were run on both revisions:

1. **Disable the lazy-loader branch for diagnosis:** the original string callback type-checks with `-d:nimKochBootstrap`. In `ast.nim`, that build define removes calls into `ast2nif`. This is evidence about the dependency chain, not a recommended build flag for embedding clients. See [baseline](results/baseline-callback-bootstrap-control.json) and [current](results/current-callback-bootstrap-control.json).
2. **Compare registration boundaries:** [callback_registration_boundary.nim](repros/callback_registration_boundary.nim) accepts the string callback through `PCtx.registerCallback`; `-d:upperBoundary` fails when the same body is sent to `implementRoutine`. See [current lower](results/current-callback-lower.json) and [upper](results/current-callback-upper.json), with matching baseline records.
3. **Check the concrete comment accessors:** [comment_hook_effect_control.nim](repros/comment_hook_effect_control.nim) declares explicit `nimcall, gcsafe` adapters around the actual `comment` and `comment=` operations. Both compile. See [baseline](results/baseline-comment-hooks-gcsafe.json) and [current](results/current-comment-hooks-gcsafe.json).

The third control is useful because it separates an unannotated indirect procedure type from an intrinsically GC-unsafe implementation. No effect casts, compiler source changes, or thread-analysis suppression were used.

## Fix directions and blast radius

**First candidate to evaluate:** preserve the concrete effect guarantee in the comment-hook procedure types and assignments. Audit all reads and assignments to both hooks, including incremental compilation's serializer and loader, then rebuild the compiler and rerun the original string callback. This is a proposal, not a verified patch: another unannotated edge could become visible after the first is repaired.

This approach has a more focused semantic goal than declaring `getString` safe via a cast. It also avoids weakening the public callback contract before establishing why it was present.

The hooks are exported compiler internals. Tightening their procedure types could reject external clients assigning unsafe callbacks even if current in-tree assignments satisfy the stronger type. Incremental loading, documentation comments and tooling are therefore the main review surface beyond the VM API. Thread-local storage addresses this particular GC-safety inference concern, but shared `PNode` mutation, interpreter reentrancy and cross-thread object sharing remain distinct questions.

**Alternative:** align `implementRoutine` with the lower-level `VmCallback` type by relaxing its callback effect requirement. This would make the example usable, but is a public compiler-API contract decision. It should be discussed with maintainers rather than assumed to be an equivalent mechanical repair.

**Other possible direction:** avoid lazy metadata inspection in the callback accessor by storing already-normalized representation information in the call shape. That touches call-shape construction and more accessors, and is disproportionate if the hook annotation is the actual defect.

Do not mark the full lazy loader `gcsafe` or cast away its effects solely to silence this report. The compiler can verify the narrow concrete adapters; retain that verification and inspect the whole path if effect information is changed.

## Suggested PR and regression scope

One focused effect-propagation/compiler-API PR after maintainers confirm the intended contract. Do not combine it with global memory replacement, FFI pointer support, or a general interpreter-concurrency claim.

Regression coverage should include the original `implementRoutine` string callback, the existing numeric callback pattern in `tests/compilerapi/tcompilerapi.nim`, and both ordinary and lazily loaded metadata paths. Check string versus cstring argument normalization and relevant wrapper types (`sink`, static and owned wrappers) without disabling the accessor's representation checks.

If hook annotations change, retain a compiler check that the concrete assigned procedures satisfy them, plus an incremental-compilation/doc-comment round trip. A truly unsafe callback should still be rejected if the public API retains its `gcsafe` contract. This round type-checked the listed controls; it did not exercise concurrent interpreters or implement a fix.

