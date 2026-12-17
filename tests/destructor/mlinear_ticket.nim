type LinearTicket = object
  id: int

proc `=copy`(dst: var LinearTicket, src: LinearTicket) {.error: "LinearTicket cannot be copied".}
proc `=destroy`(x: LinearTicket) {.error: "LinearTicket must be redeemed".}

proc redeem(t: sink LinearTicket): int =
  result = t.id
  wasMoved(t)

proc risky(cond: bool): int =
  if cond: raise newException(ValueError, "interrupted")
