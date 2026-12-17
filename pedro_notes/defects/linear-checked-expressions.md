# Checked expressions can interrupt linear discharge

## Reproduction

Save this example in `build/` to use the [ticket fixture](../../tests/destructor/mlinear_ticket.nim).

```nim
include ../tests/destructor/mlinear_ticket

var used = 0
proc divide(d: int): int =
  var t = LinearTicket(id: 1)
  result = 10 div d
  used = redeem(t)

proc lookup(s: seq[int], i: int): int =
  var t = LinearTicket(id: 1)
  result = s[i]
  used = redeem(t)

try: discard divide(0)
except DivByZeroDefect: echo used
try: discard lookup(@[], 0)
except IndexDefect: echo used
```

On Linux x86-64, `nim check` and `nim c -r` from fork release `c7333fa343be97188eeb120eedf16cfe8ba02bbb` accepted both routines.
The caller printed `0` twice.
The generated C called `raiseDivByZero` or `raiseIndexError2` and jumped to the return label before moving `t`.
Both routines should report `LinearTicket must be redeemed` at the declaration.
Placing `defer: used = redeem(t)` immediately after each declaration and removing the final assignment should let both compile and print `1` twice.

## Cause and change

The [discharge analysis](linear-discharge.md) could see a failure in a user procedure, but `canRaise` on the callee of a magic does not account for checks emitted around the expression.
Indexing and range checks have no callee at all.
The only path the analysis followed through these expressions reached `redeem`.

`compiler/injectdestructors.nim` keeps each affected scope's lowered body until the enclosing routine has been lowered.
Before optimizing it, `compiler/optimizer.nim` resolves the active checks once in lexical order so that a local `push` or `pop` also applies inside nested scopes.
Only routines with an unavailable scope destructor need this pass.
It records possible defect types for arithmetic, conversions, indexing and slicing, checked variant fields, object assignment and pointer or reference dereferences.
The flow analysis adds an exceptional exit after evaluating the operands, preserving the state at that point.
An index such as `s[redeem(t)]` can fail after redemption, while `take(t, s[i])` can fail before `take` acquires the pending sink argument.

The existing handler and `finally` logic processes those exits.
For example, `except DivByZeroDefect` handles all possible checked failures of `10 div d`.
The same handler leaves an overflow path for `low(int) div d` when `d` is `-1`.
Generated hooks can also raise during an object assignment check, so they use the same `sfNeverRaises` test as ordinary routines.

## Validation

```sh
mise run build tests/destructor/tlinear_checked.nim tests/destructor/tlinear_checked_leaks.nim
bin/nim-local check --hints:off tests/destructor/tlinear_checked.nim
```

The rejection test checks the custom diagnostic in `nim check` and `nim c`.
The executable test covers `compiles`, disabled checks, statically safe operands, a matching handler and actual discharge during exception propagation through `defer` and `finally`.
Both release stages and the native smoke test passed on Linux x86-64 with the change applied to `31ec6e11b`.
Testament passed all 17 configurations across the seven `tlinear_*.nim` tests.
The executable test also passed `nim check`, C with refc, and C++ with ORC and native exceptions.

## Limits

Safety proofs use the lowered expression, literals and declared ordinal bounds, including bounds preserved by widening conversions.
The analysis does not infer arbitrary relationships from preceding branches.
A guarded access can still need explicit cleanup if a check survives lowering.
It conservatively accounts for unsigned division by zero and nullable dereferences.
Native code can trap directly for either operation.
In particular, `std/segfaults` can turn an invalid access into `NilAccessDefect` independently of `--checks`.
This change concerns the compiler's decision to omit a prohibited cleanup.
It does not change runtime checks or guarantee unwinding after a machine fault.
