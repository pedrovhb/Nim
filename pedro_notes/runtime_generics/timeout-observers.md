# NIM-ASYNC-001: timeout wrappers erase other observers

## Result

Both original repros and the expanded
[`repros/timeout_observers.nim`](repros/timeout_observers.nim) reproduce at both
source revisions. The same observations hold with the normally configured
current compiler:

```text
source wins: wrapper=true
observer attached before wrapper: false
deadline wins: wrapper=false
observer attached after wrapper: false
source wins; observer attached after wrapper (control): true
two wrappers: second=true first=false
already completed source observer (control): true
```

An independent `all(source)` future remains unfinished after the source itself
finishes. The two-wrapper case shows an externally visible consequence beyond
the abandoned aggregate: both timers were set before immediate source completion,
but only the last wrapper sees that completion; the first incorrectly reports a
timeout. Every awaited branch in the expanded repro is bounded by a timer. This
is not a claim that timing out cancels the underlying operation.

Run the common command from [README](README.md) with
`repros/timeout_observers.nim`. ORC/C/Linux was exercised; other memory managers
and platforms need future regression coverage.

## Two independent removal points

The current
[`asyncdispatch.withTimeout`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/lib/pure/asyncdispatch.nim)
creates a returned future and a private timer future, then installs its source
handler through `fut.callback = ...`.

In
[`lib/pure/asyncfutures.nim`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/lib/pure/asyncfutures.nim),
`callback=` is explicitly destructive: it calls `clearCallbacks`, then
`addCallback`. `all` registers through `addCallback`. Therefore installing
`withTimeout` immediately removes already-registered observers, even when the
source later wins its race with the timer.

The timer handler has a second removal point. After completing the wrapper with
`false`, it calls `fut.clearCallbacks()`. This also removes observers attached
*after* wrapping. Changing the initial assignment to `addCallback` alone does
not repair the second case.

The source-wins handler clears the private `timeoutFuture` callbacks. That timer
is created for this wrapper and is not exposed by the API, so its cleanup has a
different ownership justification. The problematic cleanup targets the caller's
shared source future.

The relevant callback behavior is unchanged between the guide and requested
revisions; the current `asyncdispatch` source changes relative to the guide are
in unrelated socket-buffer handling. Causal confidence is high: source paths,
observer-order controls and the two-wrapper result agree.

## Why the complete fix needs lifetime design

The cleanup comments explicitly aim to stop retaining losing closures/futures.
Removing cleanup without a replacement can retain a wrapper until a source which
never finishes eventually disappears, and captured reference cycles matter under
ARC. This is an observer-ownership problem, with mechanical manifestations in
two calls; it should not be fixed by changing the semantics of `callback=`
globally. Existing users are entitled to its documented replacement behavior.

Two plausible directions to discuss before implementation:

1. Give the wrapper an identifiable callback registration and detach only that
   registration when its timer wins. This may use an internal helper or an agreed
   public removal API. A registration handle is less ambiguous than removing
   every occurrence of an equal closure when a caller registers the same closure
   multiple times.
2. Use an explicit shared completion state and sever its references on settlement,
   leaving a harmless callback until the source completes. This avoids an API
   extension, but retained state, cycles and never-finishing sources must be
   measured and reviewed; a `finished` boolean alone is not a lifetime solution.

Neither direction was implemented in this round.

## Correctness and blast radius

- `CallbackList` stores one callback inline and later callbacks in owned linked
  nodes. Selective removal must handle head promotion, middle/tail unlinking and
  duplicate registrations while preserving all other callbacks.
- Completion schedules callbacks through `callSoon`, then clears the source's
  list. Removing a registration after it has already been scheduled cannot
  necessarily retract the queued call. Keep the once-only `retFuture.finished`
  guard and specify safe removal of an absent/already-scheduled registration.
- Preserve source error propagation when the source wins. A source that fails
  after a timeout still belongs to its remaining observers; the wrapper must not
  swallow their notifications while dismantling its own state.
- Preserve callback ordering for already-completed futures and for completion
  chains queued before an overdue timer. `tests/async/tasyncdispatchordering.nim`
  already asserts that a completed chain beats the subsequently serviced timeout.
- Timer cleanup, callback cancellation and cancellation of the actual operation
  are distinct. This fix should not invent operation cancellation.
- Other combinators in `asyncfutures` also use `callback=`. That is a reason for a
  later audit, not a license to change all combinators in this PR. This round's
  executed evidence is specifically about `withTimeout`.

The blast radius of an internal callback-list change extends beyond
`asyncdispatch`, even if the motivating change is small. Required regressions
should cover observers before and after wrapping, both winners, multiple
wrappers, failed sources, already-completed sources, the existing ordering test,
and retention when the source never completes. Deterministic manual futures are
preferable to socket-dependent reproduction for observer preservation; socket
integration tests remain useful for existing behavior.

## Upstream decisions and suggested contribution division

The directly relevant upstream history changes the contribution recommendation.
The coordinator retrieved these PRs, comments and diffs on 2026-11-10; the local
record is `../upstream/.build/async_static_overlaps.json`.

- [#19658, “Don't clobber the callbacks in withTimeout”](https://github.com/nim-lang/Nim/pull/19658)
  proposed the initial `addCallback` change in 2022. It is **closed and unmerged**.
  [arnetheduck's response](https://github.com/nim-lang/Nim/pull/19658#issuecomment-1083323143)
  argued for a new function and possible deprecation because changing callback
  preservation silently changes which runtime operations execute. Araq
  [explicitly emphasized that runtime/compile-time compatibility distinction](https://github.com/nim-lang/Nim/pull/19658#issuecomment-1084489824).
  Zah argued against preserving buggy semantics. The discussion records a real
  design disagreement, not unanimous support for a drop-in replacement.
- [#25567, “Fix memory leak in asyncdispatch.withTimeout by clearing losing callbacks”](https://github.com/nim-lang/Nim/pull/25567)
  **merged on 2026-03-01**. It introduced both opposite-side `clearCallbacks`
  calls to reduce retained closures/futures. Its description claimed unchanged
  API behavior. The added-after-wrapper/deadline-wins repro here isolates the
  additional observer loss introduced by that cleanup, separately from the older
  installation-time replacement behavior.

The current behavior is a reproducible composition failure; whether to alter
the long-standing installation behavior of the same public function is already
an upstream compatibility question. Present that distinction explicitly.

Suggested next steps for eventual contribution:

1. Document the deadline cleanup regression independently, referencing #25567
   and using the observer-attached-*after*-wrapper repro. Propose cleanup that
   releases only this wrapper's own state while retaining the intended memory
   improvement. This should not depend on settling all older API semantics.
2. Revisit #19658 before changing the initial `callback=` behavior. Obtain an
   agreed migration/API direction, whether a new observer-preserving combinator
   or an accepted compatibility change to `withTimeout` itself.
3. If either solution needs a public registration-removal API, agree that API
   and its ownership/order rules first. An internal helper may avoid that public
   expansion, but still requires callback-list and lifetime tests.

Do not submit the old one-line change as a novel complete fix. It both repeats
a previously debated proposal and leaves the later timeout clearing problem
unresolved. Nothing was posted or patched in this investigation.
