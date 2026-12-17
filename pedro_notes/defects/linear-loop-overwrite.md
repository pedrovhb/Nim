# A generated sink loses the new owner on a loop back edge

With [the ticket fixture](../../tests/destructor/mlinear_ticket.nim), the following body creates two tickets in the loop but redeems only the last one.

```nim
var t = LinearTicket()
discard redeem(t)
var done = false
while true:
  var fresh = LinearTicket(id: ord(done))
  t = move(fresh)
  if done: break
  done = true
discard redeem(t)
```

The Linux x86-64 fork release `80f46fd10` accepted the loop in `nim check` and `nim c`.
The lowered code assigned `fresh` directly to `t` on both iterations.
The second assignment should report `LinearTicket must be redeemed`.

`emptyBefore` in `compiler/optimizer.nim` inspects a generated sink after evaluating its right-hand side.
It used the destination's state at that point both to check the overwrite and to continue the analysis.
An empty slot therefore stayed empty on the back edge.
The probe now records the precondition and models the successful first write as live on fallthrough.
A failed initializer never reaches that write.
The separate pre-overwrite destructor used for in-place construction still leaves the state unchanged because its assignment follows in the tree.

`mise run build tests/destructor/tlinear_reassign.nim tests/destructor/tlinear_reassign_leaks.nim` passed both release stages, the native smoke test and all four Testament configurations on Linux x86-64.
The regression checks the overwrite in both compiler modes and `compiles`, and executes the loop with redemption on every pass under ARC and ORC.
The proof still concerns whole locations and generated sinks.
