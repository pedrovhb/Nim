# Modulo-Defect Linear Types

## When to Reach for This

Reach for this pattern when a value represents an **obligation**—a protocol
acknowledgment, transaction commit/rollback token, event routing token, or
checked resource lease—where forgetting to explicitly consume or reject the
value on *any* normal or catchable-exception path must be a **compile-time
error**, while still allowing normal Nim code (`string`/`seq` fields, `doAssert`,
and `--mm:arc`/`--mm:orc`/`nim js`) without fighting synthetic panic edges.

## The Naive Trap

Four traps derail linear types in practice if you only mark `=destroy {.error.}`:

1. **Omitting `{.requiresInit.}` lets external callers forge empty tokens.**
   Private fields stop external code from mutating fields, but without
   `{.requiresInit.}` another module can still write `var fake: Lease` or
   `Lease()` and pass a zero-initialized token to `commit`.
2. **Conflating `try:`-block move analysis with exception leaks.**
   Two distinct compiler checks interact with `try:` blocks:
   - *Conservative `dfa.nim` last-read/move check:* moving/discharging `tok`
     inside `try:` (`commit(ensureMove(tok))`) while also referencing `tok` in
     `except:` (`reject(ensureMove(tok), ...)`) fails last-read/move analysis
     (`=dup` / `ensureMove` copy error, not a leak error) because `dfa.nim`
     conservatively links `try:` statements to `except:`.
   - *Genuine exception leak (`optimizer.nim`):* calling a `CatchableError`-raising
     proc while holding `tok` without discharging on the `except:` exit triggers
     the `=destroy` linear-leak error.
3. **Calling `wasMoved(tok)` directly on a `sink` parameter breaks `nim js`.**
   `wasMoved(tok)` marks the `sink` parameter `sfAddrTaken`, causing the JS
   backend to emit boxed parameter access (`tok_p0[0]`) inside the callee while
   callers pass an unboxed object.
4. **Duplicating `wasMoved` across sinks risks silent ARC/ORC memory leaks.**
   Once `wasMoved(local)` suppresses `=destroy`, any managed field (`string`,
   `seq`, `ref`) that you forget to `move` or `reset` leaks silently under
   ARC/ORC—especially when a field is added later to one of several sinks.

## The Pattern

Encapsulate the linear type in its owning module with `{.requiresInit.}`,
private fields, `lent` borrow getters, and a **single private `unwrap` helper**
implementing the ARC/ORC + JS-safe move-and-drain idiom
(`var local = ensureMove(tok)` -> `move` every managed field -> `wasMoved(local)`).
Keep `try:` tightly scoped around fallible helpers (or wrap fallible parsing in
`{.raises: [].}` `Option` helpers) so linear discharge stays outside `try:`:

```nim
# lease_mod.nim
type
  Lease* {.requiresInit.} = object
    id: string
    tags: seq[string]

proc `=destroy`*(x: Lease) {.error: "Lease must be explicitly committed or rejected".}
proc `=copy`*(dst: var Lease; src: Lease) {.error: "Lease cannot be copied".}
proc `=dup`*(src: Lease): Lease {.error: "Lease cannot be copied".}

proc acquireLease*(id: string; tags: seq[string]): Lease {.raises: [].} =
  Lease(id: id, tags: tags)

# Borrow read-only fields without copying or moving the linear value.
func id*(x: Lease): lent string {.inline.} = x.id
func tags*(x: Lease): lent seq[string] {.inline.} = x.tags

# Single draining exit point: keeps every managed field drained in one place
# and avoids marking the `sink` parameter `sfAddrTaken` on nim js.
proc unwrap(tok: sink Lease): (string, seq[string]) {.raises: [].} =
  var local = ensureMove(tok)
  result = (move(local.id), move(local.tags))
  wasMoved(local)

proc commit*(tok: sink Lease): string {.raises: [].} =
  let (ownedId, ownedTags) = unwrap(ensureMove(tok))
  ownedId & ":" & $ownedTags.len

proc reject*(tok: sink Lease; reason: string): string {.raises: [].} =
  let (ownedId, _) = unwrap(ensureMove(tok))
  ownedId & ":rejected:" & reason
```

Use `{.raises: [].}` helpers or tight `try:` scopes around `CatchableError`
operations so every path discharges `Lease` cleanly—while `doAssert` and
`string`/`seq` operations work naturally under modulo-`Defect` discharge:

```nim
# lease_main.nim
import std/[options, strutils]
import lease_mod

proc tryParseLimit(raw: string): Option[int] {.raises: [].} =
  try:
    some(parseInt(raw))
  except ValueError:
    none(int)

proc handleRequest(raw: string): string {.raises: [].} =
  var tok = acquireLease("tx-1", @["write", "audit"])
  doAssert tok.id.len > 0 # Defect-only check: allowed while holding `tok`!
  let parsed = tryParseLimit(raw)
  if parsed.isSome and parsed.get > 0:
    commit(ensureMove(tok))
  else:
    reject(ensureMove(tok), "bad-limit")

proc runAll(): string =
  handleRequest("42") & " | " & handleRequest("oops")

const vmOut = runAll()
let rtOut = runAll()
doAssert vmOut == rtOut
doAssert rtOut == "tx-1:2 | tx-1:rejected:bad-limit"
```

Any forgotten discharge—normal drop, branch leak, unhandled `CatchableError`, or
a local `except Defect:` handler that swallows an explicit `raise` without
discharging—is rejected at compile time with an exit-site leak witness:

```nim
# neg_unhandled_catchable.nim (must fail with "Lease must be explicitly committed or rejected")
import std/strutils
import lease_mod

proc leaky(raw: string): string =
  var tok = acquireLease("tx-2", @["io"])
  let n = parseInt(raw) # raises ValueError before `tok` is discharged!
  commit(ensureMove(tok)) & ":" & $n

echo leaky("not-an-int")
```

```nim
# neg_except_defect_leak.nim (must fail with "Lease must be explicitly committed or rejected")
import lease_mod

proc leakyCatch(cond: bool): string =
  var tok = acquireLease("tx-3", @["io"])
  try:
    if cond:
      raise newException(Defect, "boom")
  except Defect:
    return "swallowed" # leaks `tok` on early return inside `except Defect:`!
  commit(ensureMove(tok))

echo leakyCatch(true)
```

## Why It Works & Key Invariants

- **Modulo-`Defect` discharge aligns with `raises`.** On this fork (see
  [`../../pedro_notes/defects/linear-open-considerations.md`](../../pedro_notes/defects/linear-open-considerations.md)
  and [`../../pedro_notes/defects/linear-discharge.md`](../../pedro_notes/defects/linear-discharge.md)),
  `compiler/optimizer.nim` tracks all normal control flow (`fallthrough`,
  `return`, `break`, overwrites, composites) and catchable/unknown exception
  exits (`canRaise`), while ignoring uncaught `Defect` panics (such as
  `doAssert`, bounds checks, and `seq`/`string` growth). If code explicitly
  catches a `Defect` locally (`except Defect:`), an explicit `raise` inside that
  `try:` block still flows into the handler and requires discharge before
  leaving it.
- **Exit-site `LeakWitness` diagnostics.** Fallthrough leaks point at the
  local/parameter declaration; for non-fallthrough leaks, `LeakWitness` appends
  the specific `return`, `break`, or raising call site to that diagnostic.
- **Single-point move-and-drain works on every backend.**
  1. `var local = ensureMove(tok)` transfers the `sink` parameter without
     marking `tok` `sfAddrTaken`, keeping C and `nim js` calling conventions
     consistent.
  2. Moving every managed field out of `local` inside one private `unwrap`
     helper before `wasMoved(local)` suppresses `=destroy` prevents ARC/ORC heap
     leaks and gives a single place to update whenever fields change.
- **`{.requiresInit.}` + `lent` getters.** `{.requiresInit.}` rejects external
  `Lease()` / `var fake: Lease` forgery at compile time, while `lent` getters
  let callers inspect fields safely without copying or consuming `Lease`.

## Pitfalls & When Not to Use It

- **Keep `try:` tight around fallible calls.** Even when `{.raises: [].}` calls
  inside `try:` do not invent linear-leak edges, discharging `tok` inside `try:`
  while also touching `tok` in `except:` trips `dfa.nim`'s conservative
  last-read/move check. Wrap fallible work in `{.raises: [].}` `Option` helpers
  or close `try:` before calling `commit`/`reject`.
- **Update `unwrap` whenever you add a managed field.** Because `wasMoved(local)`
  suppresses `=destroy`, the compiler cannot warn if a new `string`/`seq`/`ref`
  field on `Lease` is omitted from `unwrap`; pair `unwrap` with a bounded-memory
  loop check (see [Cross-Target Verification](cross-target-verification.md)).
- **Helpers that only raise `Defect` have `{.raises: [].}`.** Because `Defect`
  is excluded from `raises`, calling a helper (including `doAssert`) inside
  `try: ... except Defect:` does not synthesize a raising edge in the caller.
  Local `except Defect:` leak enforcement applies to an explicit `raise` inside
  the `try:` block itself (as in `neg_except_defect_leak.nim` above).
- **Bind linear values to named locals before passing alongside raising
  arguments.** Linear analysis tracks named locals; temporaries constructed
  inline inside an argument list have limited coverage (see
  [`../../pedro_notes/defects/linear-wrapped-sink.md`](../../pedro_notes/defects/linear-wrapped-sink.md)
  and
  [`../../pedro_notes/defects/linear-open-considerations.md`](../../pedro_notes/defects/linear-open-considerations.md)).
- **Trust boundary of `wasMoved`.** Cross-module `wasMoved` / `` `=wasMoved` ``
  is an intentional escape hatch (see
  [`../../pedro_notes/defects/linear-discharge.md`](../../pedro_notes/defects/linear-discharge.md));
  `{.error.}` on `=destroy` prevents *accidental* drops, not adversarial
  bypasses. Expose typed discharging sinks (`commit`, `reject`) so normal
  callers never write `wasMoved`.
- **Rule of thumb — Linear vs. Affine:**
  - Use **linear types** (`=destroy {.error.}`) only for **external or protocol
    obligations**—commits, rollbacks, acknowledgments, leases, or FFI/network
    handshakes where silently dropping the value violates an external contract.
  - Use **affine types** (`=copy` / `=dup {.error.}` with a normal `=destroy`
    hook, see [Freeze-on-Move Builders](freeze-on-move-builders.md)) for
    **uncommitted in-memory drafts or builders** that must not be aliased or
    used after `freeze`, but can safely reclaim their memory if abandoned on an
    early return or error path.
- **When not to use it:** If a resource simply needs deterministic automatic
  cleanup on scope exit (file handles, mutex locks, buffers), write a regular
  `=destroy` hook (see [`../destructors.md`](../destructors.md)) instead of
  making destruction a compile error.
