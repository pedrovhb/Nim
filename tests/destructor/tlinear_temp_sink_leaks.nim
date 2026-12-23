discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c; check"
"""

include mlinear_composites

proc issue(id: int): LinearTicket {.raises: [].} = LinearTicket(id: id)

proc take(t: sink LinearTicket, n: int) =
  wasMoved(t)

proc takeWrap(w: sink Wrap, n: int) =
  var w = w
  discard redeem(move(w.t))
  wasMoved(w)

proc takePair(p: sink Pair) =
  var p = p
  discard redeem(move(p.a))
  discard redeem(move(p.b))
  wasMoved(p)

proc takeArr(a: sink array[2, LinearTicket]) =
  var a = a
  discard redeem(move(a[0]))
  discard redeem(move(a[1]))
  wasMoved(a)

proc takeTup(t: sink (LinearTicket, LinearTicket)) =
  var t = t
  discard redeem(move(t[0]))
  discard redeem(move(t[1]))
  wasMoved(t)

proc tempTicketBeforeRaise(cond: bool) =
  take(LinearTicket(), risky(cond)) #[tt.Error
                   ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_temp_sink_leaks.nim(37, 29); routine: tempTicketBeforeRaise; LinearTicket must be redeemed]#

proc tempWrapBeforeRaise(cond: bool) =
  takeWrap(Wrap(t: LinearTicket()), risky(cond)) #[tt.Error
               ^ '=destroy' is not available for type <Wrap>; may remain live if 'risky' raises ValueError at tlinear_temp_sink_leaks.nim(41, 42); routine: tempWrapBeforeRaise; LinearTicket must be redeemed]#

proc tempPairFieldRaise(cond: bool) =
  takePair(Pair(a: issue(1), b: issue(risky(cond)))) #[tt.Error
                        ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_temp_sink_leaks.nim(45, 44); routine: tempPairFieldRaise; LinearTicket must be redeemed]#

proc tempArrayElemRaise(cond: bool) =
  takeArr([issue(1), issue(risky(cond))]) #[tt.Error
                ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_temp_sink_leaks.nim(49, 33); routine: tempArrayElemRaise; LinearTicket must be redeemed]#

proc tempTupleElemRaise(cond: bool) =
  takeTup((issue(1), issue(risky(cond)))) #[tt.Error
                ^ '=destroy' is not available for type <LinearTicket>; may remain live if 'risky' raises ValueError at tlinear_temp_sink_leaks.nim(53, 33); routine: tempTupleElemRaise; LinearTicket must be redeemed]#

proc okPaths() =
  take(issue(1), 10 div 2)
  takeWrap(Wrap(t: issue(2)), 10 div 2)
  takePair(Pair(a: issue(3), b: issue(4)))
  takeArr([issue(5), issue(6)])
  takeTup((issue(7), issue(8)))

tempTicketBeforeRaise(false)
tempWrapBeforeRaise(false)
tempPairFieldRaise(false)
tempArrayElemRaise(false)
tempTupleElemRaise(false)
okPaths()
