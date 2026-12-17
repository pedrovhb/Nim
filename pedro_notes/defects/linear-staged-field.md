# A runtime field value blocks reuse of a discharged wrapper

With [the ticket fixture](../../tests/destructor/mlinear_ticket.nim), `Wrap` holds one ticket and `unwrap` moves it out.

```nim
type Wrap = object
  t: LinearTicket

proc unwrap(w: sink Wrap): LinearTicket =
  result = move(w.t)
  wasMoved(w)

proc wrapper(id: int) =
  var w = Wrap(t: LinearTicket(id: 14))
  discard redeem(unwrap(w))
  w = Wrap(t: LinearTicket(id: id))
  discard redeem(unwrap(w))
```

`bin/nim-local` built from `fc808ac0b` rejected the second assignment in `nim check`, reporting `LinearTicket must be redeemed` at the inner constructor.
Replacing `id` by a literal made the same routine compile.
Both forms should compile: the first ticket is gone before the assignment and the second one is redeemed.

An in-place assignment evaluates each owning field into a temporary first, so that an earlier field survives a failure in a later one (`stageFields` in `compiler/injectdestructors.nim`).
A literal field can be written directly and needs no temporary.
The temporary's destructor was generated and checked immediately, before the [overwrite proof](linear-reassignment.md) had run.

A staged temporary now uses the same deferred check as a local's scope cleanup.
The constructed value takes the temporary on every path here, so no destructor is needed.
A later sibling that can raise still leaves the temporary live, and that assignment keeps its diagnostic:

```nim
p = Pair(a: LinearTicket(id: id), b: LinearTicket(id: 10 div d))
```

When the destination itself is still live, the rejected pre-overwrite destructor call is removed from the lowered tree after it has been reported.
Otherwise it would count as a call that can interrupt the staged temporary and produce a second diagnostic for the same assignment.

`mise run build tests/destructor/tlinear_reassign.nim tests/destructor/tlinear_reassign_leaks.nim` passed both release stages, the native smoke test and all four Testament configurations on Linux x86-64.
The executable test runs the runtime-valued reuse under ARC and ORC.
The rejection test covers a live wrapper and an interrupted sibling field in `nim check` and `nim c`, each with a single diagnostic.
