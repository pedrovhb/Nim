discard """
  matrix: "--mm:arc; --mm:orc; --mm:refc"
  output: ""
"""

import std/options
include mlinear_composites

type Container[T] = ref object
  item: T

proc unwrap(w: sink Wrap): LinearTicket =
  result = move(w.t)
  wasMoved(w)

type AutoRedeem = object
  t: LinearTicket

var redeemed: int
proc `=destroy`(w: var AutoRedeem) =
  redeemed = redeem(move(w.t))

proc take(w: sink Wrap, n: int): int =
  result = redeem(unwrap(w)) + n

proc wrapped(d: Positive): int =
  var t = LinearTicket(id: 1)
  result = take(Wrap(t: t), 10 div d)

proc wrappedLater(d: int): int =
  let n = 10 div d # fails before the ticket exists
  var t = LinearTicket(id: 1)
  result = take(Wrap(t: t), n)

proc probe() =
  # Keep the probes local so p.a can be moved into redeem.
  static:
    doAssert not compiles((var w = Wrap(t: LinearTicket())))
    doAssert not compiles((
      var p = Pair(a: LinearTicket(), b: LinearTicket())
      discard redeem(p.a)
    ))
    doAssert not compiles((var t = (LinearTicket(), 1)))
    doAssert not compiles((var a: array[2, LinearTicket] = [LinearTicket(), LinearTicket()]))
    doAssert not compiles((var b = Box(t: LinearTicket())))
    doAssert not compiles((var b = Container[LinearTicket](item: LinearTicket())))
    doAssert not compiles((
      var b: Container[LinearTicket]
      new(b)
    ))
    doAssert compiles((var b = Container[int](item: 1)))
    doAssert not compiles((var o = some(LinearTicket())))
    doAssert not compiles((var h = Holder(hasTicket: true, t: LinearTicket())))
    doAssert compiles((
      var w = Wrap(t: LinearTicket())
      discard redeem(unwrap(w))
    ))
    doAssert compiles((var a = AutoRedeem(t: LinearTicket())))

  var w = Wrap(t: LinearTicket(id: 42))
  doAssert redeem(unwrap(w)) == 42
  var a = AutoRedeem(t: LinearTicket(id: 43))

probe()
doAssert wrapped(5) == 3
doAssert wrappedLater(2) == 6
doAssert redeemed == 43
