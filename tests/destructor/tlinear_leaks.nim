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
      ^ '=destroy' is not available for type <LinearTicket>; routine: earlyReturn; LinearTicket must be redeemed]#
  if cond: return
  discard redeem(l)

proc earlyRaise(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: earlyRaise; LinearTicket must be redeemed]#
  if cond: raise newException(ValueError, "interrupted")
  discard redeem(l)

proc beforeMove(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: beforeMove; LinearTicket must be redeemed]#
  discard risky(cond)
  discard redeem(l)

proc take(t: sink LinearTicket, arg: int) =
  wasMoved(t)

proc laterArgument(cond: bool) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: laterArgument; LinearTicket must be redeemed]#
  take(l, risky(cond))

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

proc fail() {.raises: [].} =
  raise newException(Defect, "not in raises")

proc beforeDefect() =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: beforeDefect; LinearTicket must be redeemed]#
  fail()
  discard redeem(l)

proc listed(d: int): int {.raises: [ValueError].} =
  if d < 0: raise newException(ValueError, "negative")
  result = 10 div d

proc listedOnly(d: int) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: listedOnly; LinearTicket must be redeemed]#
  try: discard listed(d)
  except ValueError: discard
  discard redeem(l)

proc indirect(cb: proc() {.raises: [].}) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: indirect; LinearTicket must be redeemed]#
  cb()
  discard redeem(l)

proc indirectListed(cb: proc() {.raises: [ValueError].}) =
  var l = LinearTicket() #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; routine: indirectListed; LinearTicket must be redeemed]#
  try: cb()
  except ValueError: discard
  discard redeem(l)

unused()
partial(true)
earlyReturn(false)
earlyRaise(false)
beforeMove(false)
laterArgument(false)
partialSink(LinearTicket(), true)
onlyField(LinearTicket())
doubleUse()
beforeDefect()
listedOnly(0)
indirect(fail)
indirectListed(proc() {.raises: [ValueError].} = discard)
