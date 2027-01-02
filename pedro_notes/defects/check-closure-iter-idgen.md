# `nim check` closure-iterator `itemId` collision in `runCheckDestructors`

## Symptom

Running `nim check` on a module containing nested closure iterators (such as
`nim_turns` `{.task.}` routines with `try`/`finally` and captured outer
parameters) fails with internal compiler errors even though `nim c --mm:orc`
compiles the exact same module cleanly:

```
Error: internal error: not part of closure object type
```

and, when a colliding freshly minted symbol is an `skField`:

```
Error: unhandled exception: lowerings.nim(357, 3) `v.kind != skField` [AssertionDefect]
```

Minimal zero-dependency reproducer:

```nim
proc outerCaptureTryFinally(a, b, c, d: string) =
  let make = proc(): iterator(): int {.closure.} =
    iterator body(): int {.closure.} =
      try:
        var x = a & b
        yield 1
        var y = c & d
        yield 2
        discard x & y
      finally:
        discard
    result = body
  let it = make()
  discard it()

outerCaptureTryFinally("a", "b", "c", "d")
```

## Root Cause

In `compiler/pipelines.nim`, `runCheckDestructors` saved each checked module's
semantic-phase `entry.idgen` in `graph.checkModuleEntries`, used `entry.idgen`
for top-level statements, but for every queued routine created a brand-new
generator via:

```nim
let idgen = if m != nil: idGeneratorFromModule(m) else: entries[0].idgen
```

`idGeneratorFromModule(m)` resets `symId` back to `m.itemId.item` (typically
`1`) and `typeId` to `0`. When `transformBody` runs `liftLambdas` and
`transformClosureIterator` on a routine in module `m`, newly minted symbols
(closure-iterator state/exception locals, temporaries, and lifted environment
fields) receive small `itemId` values that collide with already-existing
frontend symbols in `m` (such as captured parameters in `d.capturedVars`).

During `liftCapturedVars`:
- A freshly minted local in `body` whose `id` collides with an outer captured
  symbol in `d.capturedVars` enters `accessViaEnvVar` -> `getFieldFromObj`,
  which does not find it on `body`'s environment object and emits
  `internal error: not part of closure object type`.
- A freshly minted `skField` whose `id` collides with `d.capturedVars` triggers
  `assert v.kind != skField` in `lowerings.getFieldFromObj`.

Normal C/JS compilation (`cgen`/`jsgen`) never hit this because `setupBackend`
reuses the module's post-semantic `idgen` seamlessly.

## Fix

In `compiler/pipelines.nim` (`runCheckDestructors`):
- Seed a `moduleIdgens: Table[int32, IdGenerator]` map from every
  `CheckModuleEntry`'s existing `entry.idgen` so project/main-module routines
  continue monotonically past all frontend symbol and type IDs.
- For routines originating from non-project modules (e.g., instantiated
  generics from imported packages not present in `entries`), lazily allocate
  and cache one `idGeneratorForBackend(m)` per module, whose `BackendModuleBit`
  marker (`compiler/itemids.nim`) keeps all minted symbol/type/derived-field
  IDs mathematically disjoint from frontend IDs.

## Validation

- `tests/destructor/tnimcheck_closure_iter.nim` (`nim check` under `--mm:arc`
  and `--mm:orc`): reproduces both `not part of closure object type` and
  `v.kind != skField` on the unpatched compiler (`0970211`), and passes cleanly
  after the fix.
- `tests/destructor/tnimcheck_closure_iter_err.nim` (`nim check` under
  `--mm:arc` and `--mm:orc`): confirms `nim check` still enforces destructor /
  linear-leak checks inside nested closure iterators.
- Verified `nim check` (default, `--mm:arc`, `--mm:orc`) passes cleanly across
  `nim_infer_turns/examples/{test_tape_and_stream,live_agent}.nim` and all 15
  `nim_turns/examples/*.nim` (including `dual_stack_inventory.nim`,
  `http2_inventory.nim`, `snapshot.nim`, and `websocket_control.nim`).
- Verified Testament categories `closure` (38/38 C/C++ pass; 4 env skips/fails
  for absent `nodejs`/`libgc.so.1`), `iter` (`--targets:c`, 100% pass),
  `destructor` (`--targets:c`, 100% pass), and `arc` (`--targets:c`, 212 pass,
  12 skip; 1 baseline env failure `tasyncorc.nim` `Address already in use`
  reproduced identically on unpatched `0970211`).

## Remaining Limitations

None for `runCheckDestructors` symbol/type ID allocation.
