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

reused()
both(true)
both(false)
fallibleRhs(2)
fromCall()
rhsDischarges()
transfer()
lastRead()
