# A failing destination check is analysed after the assigned value

With [the ticket fixture](../../tests/destructor/mlinear_ticket.nim), `store` redeems its ticket only if the index is valid.

```nim
proc store(s: var seq[int], i: int) =
  var t = LinearTicket(id: 1)
  s[i] = redeem(t)

var s: seq[int]
store(s, 0)
```

`bin/nim-local` built from `cb613a851` accepted `store` in `nim check` and `nim c`.
At run time the index check raises `IndexDefect` before `redeem` is called, so the ticket is dropped.
The declaration should report `LinearTicket must be redeemed`.

Nim evaluates the destination of an assignment before the assigned value (`doc/manual.md`, "Order of evaluation"; `genAsgn` in `compiler/ccgstmts.nim`).
`track` in `compiler/optimizer.nim` visited the right-hand side first.
The exceptional exit of the index check therefore carried the state after `redeem`.
It now visits the destination first and marks the destination live only after the value has been evaluated.

The converse becomes acceptable: a destination that discharges the ticket may be followed by a fallible value.

```nim
proc at(s: var openArray[int], i: int): var int = s[i]

proc store(s: var seq[int], d: int) =
  var t = LinearTicket(id: 0)
  s.at(redeem(t)) = 10 div d
```

`mise run build tests/destructor/tlinear_checked.nim tests/destructor/tlinear_checked_leaks.nim` passed both release stages, the native smoke test and all four Testament configurations on Linux x86-64.
The rejection test covers `nim check` and `nim c`; the executable test covers `compiles` in both directions and runs the accessor form under ARC and ORC.

A move written directly inside a builtin index, as in `s[redeem(t)] = x`, is rejected earlier with `not the last read of 't'`.
`compiler/dfa.nim` does not record uses inside the index of an assignment destination.
Upstream 2.4.3 behaves the same way; this change leaves it alone.
