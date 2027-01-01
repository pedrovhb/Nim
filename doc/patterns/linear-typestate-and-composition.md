# Linear Typestate and Composition

## When to Reach for This

Reach for this pattern when a protocol or workflow has **ordered phases**—for
example `Draft -> Signed -> Sent`, `Opening -> Ready -> Closed`, or composite
batches holding multiple linear obligations—and you need the compiler to prove:

- Operations can only execute in valid states (`sign` cannot run twice; `send`
  cannot run on an unsigned `Draft`).
- Wrapping a linear token inside a record, tuple, or staging container **never**
  weakens leak checking across early returns or exceptions.
- Passing a freshly constructed or wrapped linear value alongside another
  argument that may raise an exception cannot silently drop the already-evaluated
  token.

## The Naive Trap

Three traps undercut multi-step linear protocols when scaling beyond a single
token:

1. **Encoding phases as a runtime `enum` state field.** A single `Tx` object with
   `phase: Phase` compiles `send(tx)` before `sign(tx)` and turns protocol
   errors into runtime assertions instead of compile-time type errors.
2. **Thinking wrapper types need their own `=destroy {.error.}` boilerplate—or
   assuming wrappers exempt fields from checking.** If `Envelope` contains a
   linear `Ticket` field, dropping `Envelope` without consuming its inner `Ticket`
   already fails at compile time because Nim propagates unavailable destructors
   to composites (`Envelope` gets an unavailable `=destroy` automatically):

   ```nim
   # trap_composite_drop.nim (must fail with "Ticket must be discharged")
   type
     Ticket {.requiresInit.} = object
       id: string
     Envelope = object
       tok: Ticket

   proc `=destroy`(x: Ticket) {.error: "Ticket must be discharged".}
   proc `=copy`(d: var Ticket; s: Ticket) {.error: "Ticket cannot be copied".}
   proc `=dup`(s: Ticket): Ticket {.error: "Ticket cannot be copied".}
   proc mk(): Ticket = Ticket(id: "t1")

   proc bad() =
     let env = Envelope(tok: mk())
     discard env

   bad()
   ```

3. **Constructing or wrapping a linear `sink` argument before a raising sibling
   argument.** In `dispatch(wrap(ensureMove(t)), parsePort(raw))`, `wrap(...)`
   evaluates left-to-right *before* `parsePort(raw)` raises `ValueError`. On
   this fork (see
   [`../../pedro_notes/defects/sink-arg-exception-unwind.md`](../../pedro_notes/defects/sink-arg-exception-unwind.md)),
   pending `sink` arguments and sink-passed constructors are staged into
   exception-guarded temporaries, so unhandled exceptions before the call
   completes are caught as compile-time leaks rather than silently leaking at
   runtime.

## The Pattern

Represent each phase as a distinct **private-field linear `object`** with
`{.requiresInit.}`, `{.error.}` `=destroy`/`=copy`/`=dup`, `lent` accessors, and
explicit state-transition procs (`sign`, `send`, `abort`) that drain one phase
via a private `unwrap` helper and construct the next phase (or a plain non-linear
`Receipt` at terminal discharge):

```nim
# tx_typestate.nim
type
  Draft* {.requiresInit.} = object
    id: string
    body: string

  Signed* {.requiresInit.} = object
    id: string
    body: string
    sig: string

  Receipt* = object
    id*: string
    status*: string

proc `=destroy`*(x: Draft) {.error: "Draft must be signed or aborted".}
proc `=copy`*(d: var Draft; s: Draft) {.error: "Draft cannot be copied".}
proc `=dup`*(s: Draft): Draft {.error: "Draft cannot be copied".}

proc `=destroy`*(x: Signed) {.error: "Signed must be sent or aborted".}
proc `=copy`*(d: var Signed; s: Signed) {.error: "Signed cannot be copied".}
proc `=dup`*(s: Signed): Signed {.error: "Signed cannot be copied".}

proc newDraft*(id, body: string): Draft {.raises: [].} =
  Draft(id: id, body: body)

func id*(x: Draft): lent string {.inline, raises: [].} = x.id
func id*(x: Signed): lent string {.inline, raises: [].} = x.id
func sig*(x: Signed): lent string {.inline, raises: [].} = x.sig

proc unwrapDraft(d: sink Draft): (string, string) {.raises: [].} =
  var local = ensureMove(d)
  result = (move(local.id), move(local.body))
  wasMoved(local)

proc unwrapSigned(s: sink Signed): (string, string, string) {.raises: [].} =
  var local = ensureMove(s)
  result = (move(local.id), move(local.body), move(local.sig))
  wasMoved(local)

proc sign*(d: sink Draft; key: string): Signed {.raises: [].} =
  let (idVal, bodyVal) = unwrapDraft(ensureMove(d))
  Signed(id: idVal, body: bodyVal, sig: key & ":" & idVal)

proc send*(s: sink Signed; target: string): Receipt {.raises: [].} =
  let (idVal, _, sigVal) = unwrapSigned(ensureMove(s))
  Receipt(id: idVal, status: "sent:" & target & ":" & sigVal)

proc abort*(d: sink Draft; reason: string): Receipt {.raises: [].} =
  let (idVal, _) = unwrapDraft(ensureMove(d))
  Receipt(id: idVal, status: "aborted:" & reason)

proc abort*(s: sink Signed; reason: string): Receipt {.raises: [].} =
  let (idVal, _, _) = unwrapSigned(ensureMove(s))
  Receipt(id: idVal, status: "aborted:" & reason)
```

Composite holders (`Batch = object; first, second: Draft` or
`Envelope = object; inner: Signed; tag: string`) inherit linearity automatically
when unpacked inside a single discharging routine—and can be safely built and
passed as `sink` arguments using `ensureMove`:

```nim
# tx_main.nim
import std/strutils
import tx_typestate

type
  Envelope = object
    tx: Signed
    route: string

proc dispatch(env: sink Envelope): Receipt {.raises: [].} =
  var local = ensureMove(env)
  var tx = move(local.tx)
  let route = move(local.route)
  wasMoved(local)
  send(ensureMove(tx), route)

proc runWorkflow(rawPort: string): string {.raises: [].} =
  var d = newDraft("m1", "payload")
  var s = sign(ensureMove(d), "k9")
  let port =
    try: parseInt(rawPort)
    except ValueError: 0
  if port > 0:
    let r = dispatch(Envelope(tx: ensureMove(s), route: "tcp:" & $port))
    r.id & "=" & r.status
  else:
    let r = abort(ensureMove(s), "bad-port")
    r.id & "=" & r.status

const vmOut = runWorkflow("443") & "|" & runWorkflow("bad")
let rtOut = runWorkflow("443") & "|" & runWorkflow("bad")
doAssert vmOut == rtOut
doAssert rtOut == "m1=sent:tcp:443:k9:m1|m1=aborted:bad-port"
```

Attempting to pass a `Draft` directly to `send`, or wrapping a `Signed` in a
`sink` argument right before a raising sibling argument, is rejected at compile
time:

```nim
# neg_pending_wrap.nim (must fail with "Signed must be sent or aborted")
import std/strutils
import tx_typestate

type Envelope = object
  tx: Signed

proc take(env: sink Envelope; port: int): Receipt =
  var local = ensureMove(env)
  var tx = move(local.tx)
  wasMoved(local)
  send(ensureMove(tx), $port)

proc leaky(rawPort: string): Receipt =
  var s = sign(newDraft("m2", "body"), "k1")
  take(Envelope(tx: ensureMove(s)), parseInt(rawPort)) # parseInt raises after Envelope is staged!

discard leaky("bad")
```

### Composing Linear Types: Tuple Destructuring, Generic `Result`/`Option`, and `nmatch`

On this fork, three common composition ergonomics work directly with `{.requiresInit.}` linear types:

1. **Exhaustive linear tuple destructuring (`var (a, b) = ...`):** Returning a
   tuple containing one or more linear values (e.g., `(Signed, string)` or
   `(Draft, Signed)`) and unpacking every slot with `var (s, tag) = ...`
   discharges the compiler-generated tuple temporary automatically across C
   (`--mm:arc`, `--mm:orc`, zero heap leaks) and `nim js`. Discarding a linear
   slot (`var (_, tag) = ...`) is still rejected at compile time (see
   [`../../pedro_notes/defects/linear-tuple-unpack.md`](../../pedro_notes/defects/linear-tuple-unpack.md)).

   ```nim
   proc signWithTag(d: sink Draft; key: string): (Signed, string) {.raises: [].} =
     var s = sign(ensureMove(d), key)
     let t = s.sig
     (ensureMove(s), t)

   proc runTuple(): string {.raises: [].} =
     var (s, tag) = signWithTag(newDraft("m3", "body"), "k2")
     let r = send(ensureMove(s), tag)
     r.id & "=" & r.status
   ```

2. **Generic `Result[LinearT, E]` / `Option[LinearT]` over `{.requiresInit.}`:**
   Constructing an inactive branch of a `case` object—such as
   `Res[Signed, string](ok: false, err: "rejected")` or
   `Opt[Signed](hasVal: false)`—skips `{.requiresInit.}` checks on the inactive
   branch while keeping active branches and non-variant fields strictly enforced
   (see [`../../pedro_notes/defects/requiresinit-inactive-case-branch.md`](../../pedro_notes/defects/requiresinit-inactive-case-branch.md)).

   ```nim
   type
     Res[T, E] = object
       case ok: bool
       of true: val: T
       of false: err: E

   proc trySign(d: sink Draft; key: string): Res[Signed, string] {.raises: [].} =
     if key.len == 0:
       discard abort(ensureMove(d), "empty-key")
       Res[Signed, string](ok: false, err: "empty-key")
     else:
       Res[Signed, string](ok: true, val: sign(ensureMove(d), key))
   ```

3. **Consuming linear `case` objects with [`pedrovhb/nmatch`](https://github.com/pedrovhb/nmatch):**
   Define a **native sum type** (`case` with unnamed discriminator), move the
   `sink` parameter into a mutable local (`var r = ensureMove(rIn)` so `nmatch`
   unwraps the concrete sum type and preserves writable views), and **move the
   linear payload out before calling `wasMoved(r)`** in every exhaustive arm:

   ```nim
   import nmatch

   type
     SumRes[T, E] = object
       case
       of Ok: val: T
       of Err: err: E

   proc finishSum(rIn: sink SumRes[Signed, string]): string {.raises: [].} =
     var r = ensureMove(rIn)
     match:
       case r
       of Ok(val: v):
         var s = move v   # transfer linear obligation BEFORE wasMoved(r)
         wasMoved(r)      # discharges wrapper on this arm
         let rec = send(ensureMove(s), "primary")
         result = rec.status
       of Err(err: e):
         let msg = move e
         wasMoved(r)
         result = "err:" & msg
   ```

   Because `nmatch` lowers exhaustive native sum types directly to Nim's native
   `case` statement (with no fallback `else` branch), `wasMoved(r)` discharges
   `r` on every path while `var s = move v` keeps the linear obligation live on
   `s` (forgetting to consume `s` still fails at compile time). Note that
   classic `case kind: Enum` object variants currently fall off `nmatch`'s
   native-sum fast path onto `if`/`elif`/`else` lowering; unpack classic enum
   variants with a plain `case r.kind` and the same `var s = move r.val; wasMoved(r)`
   order.

## Why It Works & Key Invariants

- **Phase types enforce ordering in `sem`.** Because `Draft` and `Signed` are
  distinct nominal types, calling `send` on a `Draft` or `sign` twice fails
  overload resolution before destructor analysis even runs.
- **Composite linearity is structural.** Any object, tuple, or `case` object
  holding a field whose `=destroy` is `{.error.}` inherits an unavailable
  destructor automatically (see
  [`../../pedro_notes/defects/linear-composite-destruction.md`](../../pedro_notes/defects/linear-composite-destruction.md)
  and
  [`../../pedro_notes/defects/linear-case-object-sink.md`](../../pedro_notes/defects/linear-case-object-sink.md)),
  forcing callers to either pass the composite to a `sink` consumer or unpack
  every linear field explicitly via `ensureMove`.
- **Exception-safe staging for pending `sink` arguments.** When `Envelope(tx: ...)`
  precedes a `CatchableError`-raising argument in a call, `compiler/injectdestructors.nim`
  stages the pending `sink` argument into a temporary guarded by the enclosing
  scope's exception handler, so `compiler/optimizer.nim` reports the exact
  raising call site as a leak witness unless handled (see
  [`../../pedro_notes/defects/sink-arg-exception-unwind.md`](../../pedro_notes/defects/sink-arg-exception-unwind.md)).
- **Uniform `unwrap` invariants.** Separating state into private fields + one
  `unwrap*` helper per phase preserves ARC/ORC leak-freedom, `nim js` sink
  calling conventions, and modulo-`Defect` ergonomics (see
  [Modulo-Defect Linear Types](modulo-defect-linear-types.md)).

## Pitfalls & When Not to Use It

- **Keep destructuring of composites explicit with `ensureMove`.** When unpacking
  `Envelope(tx: Signed; route: string)` inside `dispatch(env: sink Envelope)`,
  move every linear and managed field out of a `var local = ensureMove(env)`
  binding and call `wasMoved(local)` before consuming the extracted field—otherwise
  Nim sees `env` leaving scope with an unavailable composite `=destroy`.
- **Branch-divergent typestates require a sum wrapper or common terminal.** If
  one `if` branch transitions `Draft -> Signed` and the `else` branch keeps
  `Draft`, you cannot bind the result to a single `var` without wrapping both
  phases in a `case` object or discharging both branches to a shared `Receipt`.
- **Bind composite expressions cleanly rather than nesting partial moves in
  complex expressions.** Prefer `var s = sign(...)` before conditional branches
  so exit-site `LeakWitness` diagnostics point directly at the local variable
  and branch/call site.
- **When not to use it:** If valid transitions depend dynamically on runtime
  inputs without distinct compile-time consumers, or if the resource should simply
  auto-close on scope exit, a state enum or standard RAII `=destroy` is simpler.
