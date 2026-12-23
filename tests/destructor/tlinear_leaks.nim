discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c; check"
"""

include mlinear_ticket

proc unused() =
  var l = LinearTicket(id: 1) #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: unused; LinearTicket must be redeemed]#

proc partial(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: partial; LinearTicket must be redeemed]#
  if cond: discard redeem(l)

proc earlyReturn(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live on early return at tlinear_leaks.nim(20, 12); routine: earlyReturn; LinearTicket must be redeemed]#
  if cond: return
  discard redeem(l)

proc earlyRaise(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live on unhandled ValueError at tlinear_leaks.nim(26, 12); routine: earlyRaise; LinearTicket must be redeemed]#
  if cond: raise newException(ValueError, "interrupted")
  discard redeem(l)

proc beforeMove(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_leaks.nim(32, 16); routine: beforeMove; LinearTicket must be redeemed]#
  discard risky(cond)
  discard redeem(l)

proc take(t: sink LinearTicket, arg: int) =
  wasMoved(t)

proc laterArgument(cond: bool) =
  var l = LinearTicket()
  take(l, risky(cond)) #[tt.Error
       ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_leaks.nim(40, 16); routine: laterArgument; LinearTicket must be redeemed]#

proc partialSink(t: sink LinearTicket, cond: bool) = #[tt.Error
                 ^ '=destroy' is not available for type <LinearTicket>; routine: partialSink; LinearTicket must be redeemed]#
  if cond: wasMoved(t)

proc onlyField(t: sink LinearTicket) = #[tt.Error
               ^ '=destroy' is not available for type <LinearTicket>; routine: onlyField; LinearTicket must be redeemed]#
  wasMoved(t.id)

proc doubleUse() =
  var l = LinearTicket()
  discard redeem(l) #[tt.Error
                 ^ '=dup' is not available for type <LinearTicket>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 'l'; another read is done here: tlinear_leaks.nim(55, 18); routine: doubleUse; LinearTicket cannot be copied]#
  discard redeem(l)

proc wrongHandler(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_leaks.nim(60, 21); routine: wrongHandler; LinearTicket must be redeemed]#
  try: discard risky(cond)
  except IOError: discard
  discard redeem(l)

proc indirectUnknown(cb: proc()) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'cb' raises an exception at tlinear_leaks.nim(67, 5); routine: indirectUnknown; LinearTicket must be redeemed]#
  cb()
  discard redeem(l)

proc indirectWrongHandler(cb: proc() {.raises: [ValueError].}) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'cb' raises ValueError at tlinear_leaks.nim(73, 10); routine: indirectWrongHandler; LinearTicket must be redeemed]#
  try: cb()
  except IOError: discard
  discard redeem(l)

proc caughtDefectReturn(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live on early return at tlinear_leaks.nim(82, 18); routine: caughtDefectReturn; LinearTicket must be redeemed]#
  try:
    if cond: raise newException(Defect, "caught")
  except Defect: return
  discard redeem(l)

proc assignDestRaises(s: var seq[int], cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_leaks.nim(88, 10); routine: assignDestRaises; LinearTicket must be redeemed]#
  s[risky(cond)] = redeem(l)

unused()
partial(true)
earlyReturn(false)
earlyRaise(false)
beforeMove(false)
laterArgument(false)
partialSink(LinearTicket(), true)
onlyField(LinearTicket())
doubleUse()
wrongHandler(false)
indirectUnknown(proc() = discard)
indirectWrongHandler(proc() {.raises: [ValueError].} = discard)
caughtDefectReturn(false)
var s = @[0]
assignDestRaises(s, false)
