# A `raises` list or a procedure value hides a Defect before discharge

With [the ticket fixture](../../tests/destructor/mlinear_ticket.nim), both routines lose their ticket when the callee raises a `Defect`.

```nim
proc listed(d: int): int {.raises: [ValueError].} =
  if d < 0: raise newException(ValueError, "negative")
  result = 10 div d

proc listedOnly(d: int) =
  var l = LinearTicket()
  try: discard listed(d)
  except ValueError: discard
  discard redeem(l)

proc indirect(cb: proc() {.raises: [].}) =
  var l = LinearTicket()
  cb()
  discard redeem(l)
```

`bin/nim-local` built from `b4fee2be4` accepted both in `nim check`.
`listed(0)` raises `DivByZeroDefect` past the `ValueError` handler, and `cb` can raise any `Defect`.
Both declarations should report `LinearTicket must be redeemed`.

`sempass2.addRaiseEffect` deliberately leaves Defects out of a routine's exception effects.
`addRaises` in `compiler/optimizer.nim` returned after recording the listed exceptions, so a handler for those appeared to cover every exit.
A callee with an empty list was only considered when it was a routine symbol; a parameter or other value of a procedure type was skipped.

A call now adds a `Defect` exit next to the listed exceptions, and for every non-magic callee with an empty list unless the symbol has `sfNeverRaises`.
The exit has the type `Defect`, so `except Defect` or a bare `except` handles it and `except CatchableError` does not.
The pass also stops visiting the type of an object constructor.
An unresolved generic application such as `Option[T]` has the shape of a call and would otherwise count as an indirect call.

## Consequence for existing code

A handler for the listed exceptions alone no longer discharges the obligation after a call, even when the callee cannot raise a Defect in practice.

```nim
try: discard risky(cond)
except ValueError: discard
discard redeem(l)        # rejected: `risky` is not known to be Defect-free
```

Use `finally` or `defer`, or handle `Defect` as well.
Recording which analysed bodies are Defect-free would not recover this case.
The effect pass sets `canRaiseDefect` for any routine that touches a type whose hooks are not `sfNeverRaises`, which includes every exception `ref`.

## Validation

`mise run build` with all ten `tests/destructor/tlinear_*.nim` files passed both release stages, the native smoke test and all 23 Testament configurations on Linux x86-64.
`tlinear_leaks.nim` rejects the three call forms in `nim check` and `nim c`.
`tlinear_discharge.nim` runs a callback that raises a `Defect` under a `Defect` handler and checks `compiles` for the listed-only and combined handlers.
