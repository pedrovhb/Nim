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

type
  Wrap = object
    t: LinearTicket
  Pair = object
    a, b: LinearTicket

proc unwrap(w: sink Wrap): LinearTicket =
  result = move(w.t)
  wasMoved(w)

proc overwriteWrapper(id: int) =
  var w = Wrap(t: LinearTicket(id: 1))
  w = Wrap(t: LinearTicket(id: id)) #[tt.Error
  ^ '=destroy' is not available for type <Wrap>; routine: overwriteWrapper; LinearTicket must be redeemed]#
  discard redeem(unwrap(w))

proc interruptedField(id: int, cond: bool) =
  var p = Pair(a: LinearTicket(id: 1), b: LinearTicket(id: 2))
  discard redeem(move(p.a))
  discard redeem(move(p.b))
  wasMoved(p)
  p = Pair(a: LinearTicket(id: id), b: LinearTicket(id: risky(cond))) #[tt.Error
                          ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_reassign_leaks.nim(63, 62); routine: interruptedField; LinearTicket must be redeemed]#
  discard redeem(move(p.a))
  discard redeem(move(p.b))
  wasMoved(p)

type Holder = object
  case hasTicket: bool
  of true: t: LinearTicket
  of false: discard

{.push fieldChecks: off.}
proc unhold(h: sink Holder): LinearTicket =
  result = move(h.t)
  wasMoved(h)
{.pop.}

proc hold(id: int): Holder {.raises: [].} =
  Holder(hasTicket: true, t: LinearTicket(id: id))

proc overwriteCaseObject() =
  var h = hold(1)
  h = hold(2) #[tt.Error
  ^ '=destroy' is not available for type <Holder>; routine: overwriteCaseObject; LinearTicket must be redeemed]#
  discard redeem(unhold(h))

overwriteLive()
overwriteMaybe(true)
overwriteCall()
overwriteLoop()
overwriteWrapper(2)
interruptedField(3, false)
overwriteCaseObject()
