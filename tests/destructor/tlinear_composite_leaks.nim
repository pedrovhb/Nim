discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c; check"
"""

import std/options
include mlinear_composites

proc dropWrap() =
  var w = Wrap(t: LinearTicket()) #[tt.Error
      ^ '=destroy' is not available for type <Wrap>; routine: dropWrap; LinearTicket must be redeemed]#

proc dropSecond() =
  var p = Pair(a: LinearTicket(), b: LinearTicket()) #[tt.Error
      ^ '=destroy' is not available for type <Pair>; routine: dropSecond; LinearTicket must be redeemed]#
  discard redeem(p.a)

proc dropTuple() =
  var t = (LinearTicket(), 1) #[tt.Error
      ^ '=destroy' is not available for type <(LinearTicket, int)>; routine: dropTuple; LinearTicket must be redeemed]#

proc dropArray() =
  var a: array[2, LinearTicket] = [LinearTicket(), LinearTicket()] #[tt.Error
      ^ '=destroy' is not available for type <array[0..1, LinearTicket]>; routine: dropArray; LinearTicket must be redeemed]#

proc dropOption() =
  var o = some(LinearTicket()) #[tt.Error
      ^ '=destroy' is not available for type <Option>; routine: dropOption; LinearTicket must be redeemed]#

proc dropHolder() =
  var h = Holder(hasTicket: true, t: LinearTicket()) #[tt.Error
      ^ '=destroy' is not available for type <Holder>; routine: dropHolder; LinearTicket must be redeemed]#

proc take(w: sink Wrap, n: int) =
  var w = w
  discard redeem(move(w.t))
  wasMoved(w)

proc wrap(t: sink LinearTicket): Wrap = Wrap(t: t)

proc pendingWrap(cond: bool) =
  var t = LinearTicket(id: 1) #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_composite_leaks.nim(44, 25); routine: pendingWrap; LinearTicket must be redeemed]#
  take(Wrap(t: t), risky(cond))

proc pendingResult(cond: bool) =
  var t = LinearTicket(id: 1) #[tt.Error
      ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_composite_leaks.nim(49, 22); routine: pendingResult; LinearTicket must be redeemed]#
  take(wrap(t), risky(cond))

dropWrap()
dropSecond()
dropTuple()
dropArray()
dropOption()
dropHolder()
pendingWrap(false)
pendingResult(false)
