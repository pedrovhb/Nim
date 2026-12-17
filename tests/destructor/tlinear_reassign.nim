discard """
  matrix: "--mm:arc; --mm:orc"
  output: ""
"""

include mlinear_ticket

proc reused() =
  var l = LinearTicket(id: 1)
  doAssert redeem(l) == 1
  l = LinearTicket(id: 2)
  doAssert redeem(l) == 2

proc both(cond: bool) =
  var l = LinearTicket(id: 3)
  if cond: discard redeem(l)
  else: discard redeem(l)
  l = LinearTicket(id: 4)
  doAssert redeem(l) == 4

proc fallibleRhs(d: int) =
  var l = LinearTicket(id: 5)
  discard redeem(l)
  l = LinearTicket(id: 10 div d)
  doAssert redeem(l) == 5

proc makeTicket(id: int): LinearTicket {.raises: [].} =
  LinearTicket(id: id)

proc fromCall() =
  var l = LinearTicket(id: 6)
  discard redeem(l)
  l = makeTicket(7)
  doAssert redeem(l) == 7

proc rhsDischarges() =
  var l = LinearTicket(id: 8)
  l = makeTicket(redeem(l) + 1)
  doAssert redeem(l) == 9

proc transfer() =
  var l = LinearTicket(id: 10)
  discard redeem(l)
  var other = LinearTicket(id: 11)
  l = move(other)
  doAssert redeem(l) == 11

proc lastRead() =
  var l = LinearTicket(id: 12)
  discard redeem(l)
  var other = LinearTicket(id: 13)
  l = other
  doAssert redeem(l) == 13

proc transferLoop() =
  var t = LinearTicket()
  discard redeem(t)
  var done = false
  while true:
    var fresh = LinearTicket(id: ord(done))
    t = move(fresh)
    doAssert redeem(t) == ord(done)
    if done: break
    done = true

type Wrap = object
  t: LinearTicket

proc unwrap(w: sink Wrap): LinearTicket =
  result = move(w.t)
  wasMoved(w)

proc wrapper(id: int) =
  var w = Wrap(t: LinearTicket(id: 14))
  doAssert redeem(unwrap(w)) == 14
  w = Wrap(t: LinearTicket(id: id)) # the field needs a temporary
  doAssert redeem(unwrap(w)) == id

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

proc caseObject() =
  var h = hold(16)
  doAssert redeem(unhold(h)) == 16
  h = hold(17) # the generated sink would destroy the old branch
  doAssert redeem(unhold(h)) == 17

static:
  doAssert compiles((proc() =
    var l = LinearTicket(id: 1)
    discard redeem(l)
    l = LinearTicket(id: 2)
    discard redeem(l)
  ))
  doAssert not compiles((proc() =
    var l = LinearTicket(id: 1)
    l = LinearTicket(id: 2)
    discard redeem(l)
  ))
  doAssert not compiles((proc(cond: bool) =
    var l = LinearTicket(id: 1)
    if cond: discard redeem(l)
    l = LinearTicket(id: 2)
    discard redeem(l)
  ))
  doAssert not compiles((proc() =
    var l = LinearTicket(id: 1)
    discard redeem(l)
    var other = LinearTicket(id: 2)
    l = other
    discard redeem(other)
    discard redeem(l)
  ))
  doAssert not compiles((proc() =
    var t = LinearTicket()
    discard redeem(t)
    var done = false
    while true:
      var fresh = LinearTicket(id: ord(done))
      t = move(fresh)
      if done: break
      done = true
    discard redeem(t)
  ))

reused()
both(true)
both(false)
fallibleRhs(2)
fromCall()
rhsDischarges()
transfer()
lastRead()
transferLoop()
wrapper(15)
caseObject()
