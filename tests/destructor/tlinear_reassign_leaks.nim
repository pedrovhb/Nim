discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c; check"
"""

include mlinear_ticket

proc overwriteLive() =
  var l = LinearTicket(id: 1)
  l = LinearTicket(id: 2) #[tt.Error
  ^ '=destroy' is not available for type <LinearTicket>; routine: overwriteLive; LinearTicket must be redeemed]#
  discard redeem(l)

proc overwriteMaybe(cond: bool) =
  var l = LinearTicket(id: 1)
  if cond: discard redeem(l)
  l = LinearTicket(id: 2) #[tt.Error
  ^ '=destroy' is not available for type <LinearTicket>; routine: overwriteMaybe; LinearTicket must be redeemed]#
  discard redeem(l)

proc makeTicket(id: int): LinearTicket {.raises: [].} =
  LinearTicket(id: id)

proc overwriteCall() =
  var l = LinearTicket(id: 1)
  l = makeTicket(2) #[tt.Error
  ^ '=destroy' is not available for type <LinearTicket>; routine: overwriteCall; LinearTicket must be redeemed]#
  discard redeem(l)

proc overwriteLoop() =
  var t = LinearTicket()
  discard redeem(t)
  var done = false
  while true:
    var fresh = LinearTicket(id: ord(done))
    t = move(fresh) #[tt.Error
    ^ '=destroy' is not available for type <LinearTicket>; routine: overwriteLoop; LinearTicket must be redeemed]#
    if done: break
    done = true
  discard redeem(t)

overwriteLive()
overwriteMaybe(true)
overwriteCall()
overwriteLoop()
