# RFC W-5: Strict `echo` Effect Tagging and Compile-Time Tracer Escape Prevention

## Motivation (`nimjax` Audit `L-3`)

In `nimjax`, `tracePure` enforces functional purity on user-supplied tracing callbacks via `{.forbids: [IOEffect].}` (`src/nimjax/transforms/tracer.nim:436-452`). While `std/syncio` routines such as `stdout.writeLine` and `readFile` carry `{.tags: [WriteIOEffect].}` / `{.tags: [ReadIOEffect].}` and are statically rejected by `tracePure`, `system.echo` slipped through `.forbids: [IOEffect]`.

### Root Cause in `lib/system.nim` and `compiler/sempass2.nim`

1. `lib/system.nim:1903` declares `echo` as:
   ```nim
   proc echo*(x: varargs[typed, `$`]) {.magic: "Echo", gcsafe, sideEffect.}
   ```
   carrying `magic: "Echo"` and `sideEffect`, but **no explicit `tags:` pragma**.
2. In `compiler/sempass2.nim` (`setEffectsForProcType`), when a proc has `tagsSpec.isNil` and `s.magic != mNone`, Nim unconditionally initializes `effects[tagEffects]` to an empty `nkArgList` (`tags: []`). Although `setEffectsForProcType` already special-cases `s.magic != mEcho` to keep `echo` side-effecting (excluding `tfNoSideEffect`), it still gave `echo` an empty tag list.
3. Consequently, `echo` was invisible to `.forbids: [IOEffect]`, `.forbids: [WriteIOEffect]`, and `.tags: []`.

## Part 1: Opt-in Strict `echo` Effect Tagging (`DebugIOEffect`)

### Effect Hierarchy (`lib/system/exceptions.nim`)

```
RootEffect
└── IOEffect
    ├── ReadIOEffect
    ├── ExecIOEffect
    └── WriteIOEffect
        └── DebugIOEffect   <-- new
```

Because `DebugIOEffect <: WriteIOEffect <: IOEffect`, Nim's existing `subtypeRelation` in `sempass2.nim` and `types.nim` automatically enforces:
- `{.forbids: [IOEffect].}` rejects `echo` (direct and transitive, including callback compatibility checks like `tracePure`).
- `{.forbids: [WriteIOEffect].}` rejects `echo`.
- `{.forbids: [DebugIOEffect].}` rejects `echo`.
- `{.forbids: [ReadIOEffect].}` permits `echo`.
- `{.tags: [].}` rejects `echo`; `{.tags: [DebugIOEffect].}`, `{.tags: [WriteIOEffect].}`, and `{.tags: [IOEffect].}` permit `echo`.
- `system.debugEcho` keeps its explicit `{.magic: "Echo", noSideEffect, tags: [], raises: [].}` signature and remains available as an explicit, intentional debugging escape hatch.
- `{.cast(tags: []).}: echo ...` continues to override `DebugIOEffect` locally.

### Activation Switches (100% Backward Compatible by Default)

Two opt-in activation paths are provided:
1. **Project-wide define:** `-d:nimStrictEchoEffect` (also exposed via `defined(nimHasStrictEchoEffect)`). Tags `system.echo` directly in `lib/system.nim` and in `sempass2.nim` (`setEffectsForProcType` and `trackCall`).
2. **Experimental feature:** `--experimental:strictEchoEffect` (CLI) or `{.experimental: "strictEchoEffect".}` (per-module pragma). Because `system.nim` is analyzed once before user modules, `sempass2.nim` (`trackCall`) checks `strictEchoEffect in tracked.c.features` at `mEcho` call sites (excluding `sfNoSideEffect` / `tfNoSideEffect`, i.e., `debugEcho`), so per-module activation works without recompiling `system.nim`.

When neither switch is enabled, `echo` retains its historical `tags: []` behavior, preserving full backward compatibility across existing Nim codebases and the stdlib.

## Part 2: Compile-Time Tracer Escape Prevention

A second classic soundness hazard in tracing AD/JIT frameworks (such as JAX and `nimjax`) is **tracer escape** — leaking a `TracedVal` outside `tracePure` into an outer mutable variable or closure, or mixing `TracedVal`s from nested `jit`/`grad`/`vmap` tracing scopes.

### Design Comparison

| Mechanism | Prevents returning `TracedVal` | Prevents outer `var` escape | Prevents cross-scope mixing (`nested trace`) | Prevents closure capture escape | Runtime overhead | Compiler changes needed |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Generative phantom scope tag** (`ScopedVal[TraceScope]` + `template traceScopedPure`) + `{.noSideEffect, forbids: [IOEffect].}` | Yes (template returns `IrGraph`, not `ScopedVal`) | Yes (`TraceScope` is gensymmed and unnameable outside the block) | Yes (nested scopes generate distinct nominal `TraceScope` types) | Yes (`noSideEffect` forbids writing to outer `var` closures/globals) | Zero (`Scope` is phantom) | None beyond strict `echo` effect |
| **`lent` borrowed handle** (`lent TraceCtx`) | Yes (stack-local `lent` escape rejected by `varpartitions`) | Partial (`lent` applies to views/returns, not value copies of plain `int` IDs inside `TracedVal`) | No (two `lent TraceCtx` values share the same type `TraceCtx`) | Partial | Zero | Would require existential/higher-rank lifetimes (`for<'s>`) |

### Recommended Pattern for `nimjax`

Use a generative phantom scope parameter (`ScopedVal*[Scope]`) instantiated inside a hygienic `template traceScopedPure`:

```nim
template traceScopedPure*(graphName: string; argSym: untyped; body: untyped): IrGraph =
  block:
    type TraceScope {.gensym.} = object
    let b = TraceBuilder(nodes: @[])
    let inp = ScopedVal[TraceScope](id: 0, builder: b)
    proc tracedBody(argSym: ScopedVal[TraceScope]): ScopedVal[TraceScope] {.
        nimcall, noSideEffect, forbids: [IOEffect].} =
      body
    let outVal = tracedBody(inp)
    IrGraph(name: graphName, nodes: b.nodes, outId: outVal.id)
```

This achieves Haskell `ST s` / Rust higher-rank lifetime (`for<'s>`) rank-2 scope isolation directly in Nim today, with zero runtime overhead, and pairs directly with `-d:nimStrictEchoEffect` to close both tracer-escape and stdout-effect leaks statically at compile time.

### Future Compiler Ergonomics (Optional Follow-Up)

- A first-class `proc` signature syntax for rank-2 generative parameters (e.g., `proc tracePure(body: proc[S](args: seq[TracedVal[S]]): seq[TracedVal[S]] {.forbids: [IOEffect].})`) would allow `tracePure` to remain a regular `proc` rather than a `template`, avoiding template expansion hygiene edge cases while keeping identical zero-cost monomorphization.

## Verification

- `tests/effects/tstrict_echo_and_scoped_tracer.nim` (positive + negative checks for `DebugIOEffect <: WriteIOEffect <: IOEffect`, transitive callbacks, `debugEcho`, `{.cast(tags: []).}`, generative `traceScopedPure` escape/cross-scope/closure/echo rejection, and `lent` local escape rejection).
- `tests/effects/tstrict_echo_experimental.nim` (per-module `{.experimental: "strictEchoEffect".}` rejection test).
- Full `tests/effects/` Testament C suite (`./bin/testament --nim:bin/nim_dev --targets:c category effects`).
- Direct verification against `nimjax`'s `tracePure` (`src/nimjax/transforms/tracer.nim`) confirming `echo`-only callbacks are rejected with `The effect DebugIOEffect is forbidden by .forbids: [IOEffect]` under both `-d:nimStrictEchoEffect` and `--experimental:strictEchoEffect`, and accepted without the flag.
