# Freeze-on-Move Builders

## When to Reach for This

Reach for this pattern when building validated or immutable artifacts
incrementally—configuration snapshots, query plans, symbol tables, routing
manifests—and you want all three properties together:

- **Ergonomic mutable assembly** (`addRule`, `setTimeout`) without allocating a
  fresh copy on every setter call.
- **Compile-time use-after-freeze rejection** so callers cannot accidentally
  keep mutating a builder after `freeze(...)` has produced the final artifact.
- **Zero-copy buffer handoff and zero-copy read access** across C (`--mm:arc`,
  `--mm:orc`), Nim VM (`const`), and `nim js`—while still letting callers
  abandon a half-built builder cleanly if they change their mind.

## The Naive Trap

Standard builder APIs in Nim usually suffer one of three flaws:

1. **`proc freeze(b: var Builder): Artifact` leaves a zombie builder.** Moving
   or resetting `b`'s fields inside a `var` method lets callers keep calling
   `b.add(...)` *after* `freeze(b)`, silently mutating an emptied builder—or,
   if `freeze` copies instead of moving, paying an unnecessary `O(N)` copy on
   every buffer.
2. **Marking `=destroy {.error.}` forces cleanup ceremony on abandoned
   builders.** Unlike linear obligations (see
   [Modulo-Defect Linear Types](modulo-defect-linear-types.md)), an
   unfrozen builder usually holds no external obligation and *should* clean up
   automatically if an early return drops it before `freeze`.
3. **Returning copies instead of `lent` views reintroduces allocations on reads.**
   Conversely, in older VM builds, `lent` getters on by-value objects could
   alias freed callee frames when chaining or comparing multiple results.

## The Pattern

Separate the mutable **`Builder`** (non-copyable via `=copy`/`=dup {.error.}`,
with **default normal `=destroy`**) from the immutable **`Snapshot`** (private
fields, `{.requiresInit.}`, and `lent` borrow getters). Consume the builder via
`freeze*(b: sink Builder): Snapshot`, draining its `seq`/`string` fields in O(1)
with `var local = ensureMove(b)` and `wasMoved(local)`:

```nim
# config_builder.nim
type
  ConfigBuilder* = object
    name: string
    routes: seq[string]
    maxRetries: int

  ConfigSnapshot* {.requiresInit.} = object
    fName: string
    fRoutes: seq[string]
    fMaxRetries: int

# Affine (move-once, copy-forbidden) builder: normal `=destroy` still frees
# abandoned builders automatically, while `=copy`/`=dup {.error.}` turns
# use-after-freeze into a compile-time error.
proc `=copy`*(dst: var ConfigBuilder; src: ConfigBuilder)
  {.error: "ConfigBuilder cannot be copied; move it into freeze()".}
proc `=dup`*(src: ConfigBuilder): ConfigBuilder
  {.error: "ConfigBuilder cannot be copied; move it into freeze()".}

proc initConfigBuilder*(name: string; maxRetries = 3): ConfigBuilder {.raises: [].} =
  ConfigBuilder(name: name, routes: @[], maxRetries: maxRetries)

proc addRoute*(b: var ConfigBuilder; route: string) {.raises: [].} =
  if route.len > 0:
    b.routes.add(route)

proc setMaxRetries*(b: var ConfigBuilder; n: int) {.raises: [].} =
  b.maxRetries = max(0, n)

proc freeze*(b: sink ConfigBuilder): ConfigSnapshot {.raises: [].} =
  ## Validates/canonicalizes and moves accumulated buffers in O(1).
  var local = ensureMove(b)
  let nameVal = move(local.name)
  var routesVal = move(local.routes)
  let retriesVal = local.maxRetries
  wasMoved(local)
  if routesVal.len == 0:
    routesVal.add("/")
  ConfigSnapshot(fName: nameVal, fRoutes: routesVal, fMaxRetries: retriesVal)

# Zero-copy read-only views on the frozen artifact (VM-safe via 9931f8a).
func name*(s: ConfigSnapshot): lent string {.inline, raises: [].} = s.fName
func routes*(s: ConfigSnapshot): lent seq[string] {.inline, raises: [].} = s.fRoutes
func maxRetries*(s: ConfigSnapshot): int {.inline, raises: [].} = s.fMaxRetries
```

Callers mutate `b` naturally, transfer ownership via `freeze(ensureMove(b))`,
read fields via `lent` getters without copying, and may freely abandon an
unfrozen builder on early error paths:

```nim
# config_main.nim
import config_builder

proc buildAndInspect(addApi: bool): string {.raises: [].} =
  var b = initConfigBuilder("edge")
  b.addRoute("/health")
  if not addApi:
    # Abandoned builder cleans up automatically via normal `=destroy`!
    var fallback = initConfigBuilder("minimal")
    fallback.setMaxRetries(1)
    let snap = freeze(ensureMove(fallback))
    return snap.name & ":" & $snap.routes.len & ":" & $snap.maxRetries
  b.addRoute("/v1/items")
  let snap = freeze(ensureMove(b))
  let r0 = snap.routes[0]
  snap.name & ":" & r0 & ":" & $snap.routes.len

const vmOut = buildAndInspect(true) & " | " & buildAndInspect(false)
let rtOut = buildAndInspect(true) & " | " & buildAndInspect(false)
doAssert vmOut == rtOut
doAssert rtOut == "edge:/health:2 | minimal:1:1"
```

Any attempt to copy `b` or mutate `b` *after* `freeze(ensureMove(b))` is
rejected across C (`--mm:arc`, `--mm:orc`), VM, and JS:

```nim
# neg_use_after_freeze.nim (must fail with "ConfigBuilder cannot be copied; move it into freeze()")
import config_builder

proc bad() =
  var b = initConfigBuilder("edge")
  b.addRoute("/health")
  discard freeze(ensureMove(b))
  b.addRoute("/late") # compile error: `b` was already moved into freeze()!

bad()
```

## Why It Works & Key Invariants

- **Affine (`=copy {.error.}`) vs. linear (`=destroy {.error.}`).** Disabling
  only `=copy` and `=dup` while leaving Nim's generated `=destroy` intact creates
  an *affine* (at-most-once) builder: `b` can be dropped safely before
  `freeze`, yet once `freeze(ensureMove(b))` moves `b`, `dfa.nim` sees a
  subsequent read (`b.addRoute(...)`) as requiring a copy of a non-copyable type
  and rejects it at compile time.
- **Zero-copy `ensureMove` + `wasMoved(local)` drain.** Binding
  `var local = ensureMove(b)` and moving every managed field (`string`, `seq`,
  `ref`) before `wasMoved(local)` avoids marking the `sink` parameter
  `sfAddrTaken` on `nim js`, transfers heap buffers without reallocation on C
  ARC/ORC, and leaves nothing for `=destroy` to leak.
- **VM-safe `lent` getters.** Reading `snap.name` or `snap.routes` borrows into
  caller-owned storage with zero copy; on this fork (`9931f8a`, see
  [`../../pedro_notes/defects/vm-lent-getter-aliasing.md`](../../pedro_notes/defects/vm-lent-getter-aliasing.md)),
  the VM passes parameter 0 of non-macro `lent`-returning routines by address
  just like C so multiple or chained `lent` calls never alias freed frames.

## Pitfalls & When Not to Use It

- **Keep all managed fields listed inside `freeze`.** Because `wasMoved(local)`
  suppresses `=destroy(local)`, any newly added `string`/`seq`/`ref` field on
  `ConfigBuilder` that you forget to `move` out in `freeze` will leak under
  ARC/ORC. Verify with a runtime heap-stability loop (see
  [Cross-Target Verification](cross-target-verification.md)).
- **Prefer explicit `ensureMove(b)` at the `freeze` call site.** Passing `freeze(b)` without `ensureMove(b)` still works if `b`
  is demonstrably on its last read, whereas `freeze(ensureMove(b))` makes the
  ownership handoff explicit and rejects accidental reuse even under refactoring.
- **Be careful with fluent chaining on `var Builder`.** Returning `var ConfigBuilder`
  from setters (`b.addRoute("/a").addRoute("/b")`) works on lvalues, while
  mixing `var` returns with `sink` freeze (`initConfigBuilder(...).addRoute(...).freeze()`)
  will trip `=copy` unless setters are either statement-style or also take/return
  `sink ConfigBuilder`.
- **When not to use it:** If abandoning an unfinished builder must itself be a
  compile-time error (e.g., an allocated transaction or remote lock), add
  `=destroy {.error.}` and an explicit `discardBuilder`/`abort` sink (see
  [Modulo-Defect Linear Types](modulo-defect-linear-types.md)). If the object
  has only 2–3 plain fields with no validation/normalization step, a plain
  value constructor is simpler.
