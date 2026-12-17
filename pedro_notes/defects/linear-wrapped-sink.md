# A ticket wrapped into a pending sink argument loses its obligation

With [the composite fixture](../../tests/destructor/mlinear_composites.nim) and a consumer `take(w: sink Wrap, n: int)`, the ticket is moved into the first argument before the second one is evaluated.

```nim
proc wrap(t: sink LinearTicket): Wrap = Wrap(t: t)

proc pendingWrap(d: int) =
  var t = LinearTicket(id: 1)
  take(Wrap(t: t), 10 div d)

proc pendingResult(d: int) =
  var t = LinearTicket(id: 1)
  take(wrap(t), 10 div d)
```

`bin/nim-local` built from `6d7947c4f` accepted both routines in `nim check`.
With `d == 0` the division raises after `t` has been emptied and before `take` receives the wrapper, so nothing redeems the ticket.
Both declarations should report `LinearTicket must be redeemed`.

`track` in `compiler/optimizer.nim` already keeps a moved argument live on exits taken while later arguments are evaluated.
It recognised the transfer only when the sink parameter's type was the ticket's own type.
The check now accepts any sink parameter whose type stores the ticket's type by value: object fields including inherited ones, tuples, arrays, sequences and distinct types.
This covers a constructor around the moved local and a nested call which returns the wrapper.

`mise run build` with all ten `tests/destructor/tlinear_*.nim` files passed both release stages, the native smoke test and all 23 Testament configurations on Linux x86-64.
`tlinear_composite_leaks.nim` rejects both forms in `nim check` and `nim c`.
`tlinear_composites.nim` runs the wrapper transfer with a divisor that cannot fail and with the division placed before the ticket exists, under ARC, ORC and refc.

The test is on types.
A nested call that redeems the ticket and returns an unrelated wrapper of the same type is treated as pending too.
That wrapper would be dropped on the same path.
