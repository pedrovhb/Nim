discard """
  matrix: "--mm:arc; --mm:orc"
  output: ""
"""

import mlinear_public_ticket

proc escape() =
  var a = LinearTicket(id: 1)
  wasMoved(a)
  var b = LinearTicket(id: 2)
  `=wasMoved`(b)

proc redeemOne(): int =
  var c = LinearTicket(id: 3)
  result = redeem(c)

static:
  doAssert compiles((proc() =
    var a = LinearTicket(id: 1)
    wasMoved(a)
  ))
  doAssert compiles((proc() =
    var b = LinearTicket(id: 2)
    `=wasMoved`(b)
  ))
  doAssert not compiles((proc() =
    var c = LinearTicket(id: 3)
    discard c.id
  ))

escape()
doAssert redeemOne() == 3
