discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c; check"
"""

include mlinear_ticket

type Variant = object
  case present: bool
  of true: value: int
  else: discard

proc divide(d: int): int =
  var t = LinearTicket(id: 1) #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: divide; LinearTicket must be redeemed]#
  result = 10 div d
  discard redeem(t)

proc lookup(s: seq[int], i: int): int =
  var t = LinearTicket(id: 1) #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: lookup; LinearTicket must be redeemed]#
  result = s[i]
  discard redeem(t)

proc store(s: var seq[int], i: int) =
  var t = LinearTicket(id: 1) #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: store; LinearTicket must be redeemed]#
  s[i] = redeem(t)

proc overflow(i: int): int =
  var t = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: overflow; LinearTicket must be redeemed]#
  result = i + 1
  discard redeem(t)

proc narrow(i: int): int8 =
  var t = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: narrow; LinearTicket must be redeemed]#
  result = int8(i)
  discard redeem(t)

proc field(v: Variant): int =
  var t = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: field; LinearTicket must be redeemed]#
  result = v.value
  discard redeem(t)

proc deref(p: ref int): int =
  var t = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: deref; LinearTicket must be redeemed]#
  result = p[]
  discard redeem(t)

proc take(t: sink LinearTicket, arg: int) =
  discard redeem(t)

proc laterArgument(d: int) =
  var t = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: laterArgument; LinearTicket must be redeemed]#
  take(t, 10 mod d)

proc wrongHandler(d: int): int =
  var t = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: wrongHandler; LinearTicket must be redeemed]#
  try: result = low(int) div d
  except DivByZeroDefect: discard # low(int) div -1 can still overflow
  discard redeem(t)

{.push floatChecks: on.}
proc floating(d: float): float =
  var t = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: floating; LinearTicket must be redeemed]#
  result = d / d
  discard redeem(t)
{.pop.}

discard divide(0)
discard lookup(@[], 0)
var s: seq[int]
store(s, 0)
discard overflow(high(int))
discard narrow(256)
discard field(Variant())
discard deref(nil)
laterArgument(0)
discard wrongHandler(-1)
discard floating(0.0)
