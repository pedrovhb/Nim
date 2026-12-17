# A case object's generated sink is rejected before the overwrite proof

With [the ticket fixture](../../tests/destructor/mlinear_ticket.nim), `Holder` owns a ticket in one branch.

```nim
type Holder = object
  case hasTicket: bool
  of true: t: LinearTicket
  of false: discard

{.push fieldChecks: off.}
proc unhold(h: sink Holder): LinearTicket =
  result = move(h.t)
  wasMoved(h)
{.pop.}

proc hold(id: int): Holder {.raises: [].} =
  Holder(hasTicket: true, t: LinearTicket(id: id))

proc caseObject() =
  var h = hold(16)
  discard redeem(unhold(h))
  h = hold(17)
  discard redeem(unhold(h))
```

`bin/nim-local` built from `fc808ac0b` rejected the second assignment in `nim check` with `'=sink' is not available for type <Holder>`.
The same routine with a plain object compiles since [linear reassignment](linear-reassignment.md).
It should compile here too, and an overwrite of a live `Holder` should report the unavailable `=destroy`.

A generated sink for a case object destroys the old branch before it assigns the discriminator.
`fillBodyObj` in `compiler/liftdestructors.nim` switches the lifter to `attachedDestructor` for that part, and [composite destruction](linear-composite-destruction.md) then marks the hook being built, here the sink, as unavailable.
`genSink` in `compiler/injectdestructors.nim` diagnosed the sink call immediately, before registering it for the overwrite proof.

`genSink` now defers the diagnostic whenever it registers a generated sink for that proof.
If the destination is empty the call becomes a plain first write, as for other objects.
Otherwise the existing `=destroy` diagnostic is reported once at the assignment.
A user-defined sink is still checked immediately.

`mise run build` with all ten `tests/destructor/tlinear_*.nim` files passed both release stages, the native smoke test and all 23 Testament configurations on Linux x86-64.
The executable test reuses a discharged case object under ARC and ORC.
The rejection test covers the live overwrite in `nim check` and `nim c`.
