discard """
  matrix: "--mm:arc; --mm:orc"
  output: "redeemed: 99"
"""

include mlinear_ticket

proc main() =
  var l = LinearTicket(id: 99)
  echo "redeemed: ", redeem(l)

proc branches(cond: bool) =
  var l = LinearTicket(id: 1)
  if cond: discard redeem(l)
  else: discard redeem(l)

  var other = LinearTicket(id: 2)
  case cond
  of true: doAssert redeem(other) == 2
  of false: doAssert redeem(other) == 2

proc forward(t: sink LinearTicket): int =
  var tmp = ensureMove(t)
  result = tmp.id
  `=wasMoved`(tmp)

proc exits(cond: bool, redeemed: var int) =
  var l = LinearTicket(id: 3)
  try:
    if cond: return
    discard risky(not cond)
  finally:
    redeemed = forward(l)

proc caught(cond: bool) =
  if not cond: return
  var l: LinearTicket
  try:
    discard risky(cond)
  except ValueError, Defect: # `raises` never lists a Defect
    discard
  discard redeem(l)

proc callback(cb: proc() {.raises: [].}): int =
  var l = LinearTicket(id: 4)
  try: cb()
  except Defect: discard
  result = redeem(l)

proc probe(t: sink LinearTicket, cond: bool) =
  # The expression doesn't own the enclosing procedure's sink parameter.
  static:
    doAssert compiles((
      var l = LinearTicket()
      discard redeem(l)
    ))
    doAssert compiles((
      var l = LinearTicket()
      if cond: discard redeem(l)
      else: discard redeem(l)
    ))
    doAssert compiles((
      var l = LinearTicket()
      discard redeem(move(l))
    ))
    doAssert not compiles((var l = LinearTicket()))
    doAssert not compiles((
      var l = LinearTicket()
      if cond: discard redeem(l)
    ))
    doAssert not compiles((
      var l = LinearTicket()
      discard redeem(l)
      discard redeem(l)
    ))
    doAssert not compiles((
      var l = LinearTicket()
      discard cond and redeem(l) == 0
    ))
    doAssert not compiles((
      var l = LinearTicket()
      try: discard risky(cond)
      except IOError: discard
      discard redeem(l)
    ))
    doAssert not compiles((
      var l = LinearTicket()
      try: discard risky(cond)
      except ValueError: discard
      discard redeem(l)
    ))
    doAssert compiles((
      var l = LinearTicket()
      try: discard risky(cond)
      except CatchableError, Defect: discard
      discard redeem(l)
    ))
    doAssert not compiles((
      var l = LinearTicket()
      while cond:
        wasMoved(l)
        break
    ))
    doAssert not compiles((
      var l = LinearTicket()
      wasMoved(l)
      inc l.id
    ))
    doAssert not compiles((
      var l = LinearTicket()
      let p = addr l
      wasMoved(l)
      p[].id = 42
    ))
    doAssert not compiles((proc(x: sink LinearTicket) = discard))
    doAssert compiles((proc(x: sink LinearTicket) = wasMoved(x)))
    doAssert compiles((proc(x: sink LinearTicket) = `=wasMoved`(x)))
  wasMoved(t)

main()
doAssert callback(proc() = discard) == 4
doAssert callback(proc() = raise newException(Defect, "not in raises")) == 4
for cond in [true, false]:
  branches(cond)
  caught(cond)
  var redeemed = 0
  try:
    exits(cond, redeemed)
    doAssert cond
  except ValueError:
    doAssert not cond
  doAssert redeemed == 3
probe(LinearTicket(), true)
