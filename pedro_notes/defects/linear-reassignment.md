# Reusing a discharged linear local

## Symptom

The fork release `c7333fa343be97188eeb120eedf16cfe8ba02bbb` rejects this program in `nim check` and `nim c`, reporting `LinearTicket must be redeemed` at the second assignment.

```nim
include ../../tests/destructor/mlinear_ticket

proc reuse() =
  var l = LinearTicket(id: 1)
  discard redeem(l)
  l = LinearTicket(id: 2)
  discard redeem(l)
```

The first ticket is gone before the assignment. The second ticket is also redeemed. Both commands should accept the procedure. An assignment that overwrites a live ticket, including one that is live on only one branch, must still fail with the custom destructor message.

## Cause and change

`compiler/injectdestructors.nim` eagerly emitted and checked `=destroy(l)` when it lowered an in-place constructor assignment. At that point it had not yet considered the preceding `redeem(l)`. A call result assigned through a generated `=sink` also reached scope analysis with an apparent live destination while the sink operation could fail.

The injector now records the pre-overwrite destructor when it has an error pragma and the destination is a local symbol. Before optimizing the lowered routine, the ownership analysis in `compiler/optimizer.nim` evaluates the state at that exact call. It removes the call only if every path reaching it has an empty destination. For generated `=sink`, it evaluates the right-hand side first and changes the call to a direct first write only when the destination is then empty. If any path is live or escaped, it reports the existing unavailable-destructor error.

The analysis follows the same branches and exception paths used for scope cleanup. Evaluating an initializer can fail while the destination is empty, and that failure does not create an obligation for the destination.

## Validation

`mise run build tests/destructor/tlinear_reassign.nim tests/destructor/tlinear_reassign_leaks.nim tests/destructor/tlinear_discharge.nim tests/destructor/tlinear_leaks.nim tests/destructor/tlinear_checked.nim tests/destructor/tlinear_checked_leaks.nim` passed two release build stages, the smoke test, and all 12 Testament configurations on Linux x86-64.

The positive regression runs reuse after a single discharge, after discharge on both branches, from a procedure result, with discharge in the right-hand side, and with a checked operation in the new initializer. It also checks `system.compiles`. The negative regression checks `nim check`, `nim c`, and `system.compiles` for live and conditional overwrites, including a procedure result.

## Limits

The proof applies to whole local assignments using an in-place constructor or a generated `=sink`. Assignments through a user-defined sink hook and field writes retain their existing checks. An explicit `wasMoved` is still an escape hatch as documented in [linear discharge](linear-discharge.md).
