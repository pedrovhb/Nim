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
  except ValueError: # linear discharge is modulo Defects, matching `raises`
    discard
  discard redeem(l)

proc callback(cb: proc() {.raises: [].}): int =
  var l = LinearTicket(id: 4)
  cb()
  result = redeem(l)

proc callbackListed(cb: proc() {.raises: [ValueError].}): int =
  var l = LinearTicket(id: 5)
  try: cb()
  except ValueError: discard
  result = redeem(l)

proc withAssert(cond: bool): int =
  var l = LinearTicket(id: 6)
  doAssert cond
  if not cond:
    raise newException(AssertionDefect, "unreachable")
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
    doAssert compiles((
      var l = LinearTicket()
      try: discard risky(cond)
      except ValueError: discard
      discard redeem(l)
    ))
    doAssert compiles((
      var l = LinearTicket()
      try: discard risky(cond)
      except CatchableError: discard
      discard redeem(l)
    ))
    doAssert compiles((
      var l = LinearTicket()
      if cond: raise newException(AssertionDefect, "bug")
      discard redeem(l)
    ))
    doAssert not compiles((proc() =
      var l = LinearTicket()
      try: raise newException(Defect, "caught locally")
      except Defect: return
      discard redeem(l)
    ))
    doAssert not compiles((proc(cb: proc()) =
      var l = LinearTicket()
      cb()
      discard redeem(l)
    ))
    doAssert compiles((proc(cb: proc() {.raises: [].}) =
      var l = LinearTicket()
      cb()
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
doAssert callbackListed(proc() {.raises: [ValueError].} = raise newException(ValueError, "v")) == 5
doAssert withAssert(true) == 6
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
