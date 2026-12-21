discard """
  matrix: "--mm:arc; --mm:orc"
  targets: "c js"
  output: ""
"""

include mlinear_ticket

type
  Variant = object
    case present: bool
    of true: value: int
    else: discard
  Child = ref object of RootObj
    value: int
  BaseValue = object of RootObj
    text: string
  DerivedValue = object of BaseValue

proc at(s: var openArray[int], i: int): var int = s[i]

template beforeMove(body: untyped): bool =
  compiles((
    var t = LinearTicket()
    discard body
    discard redeem(t)
  ))

proc probe(i: int, s: seq[int], a: array[3, int], j: range[0..2], d: Positive,
           p: ptr int, v: Variant, r: RootRef, f: float, u: uint, z: string,
           o: openArray[int], target: var BaseValue, child: DerivedValue,
           cond: bool) =
  static:
    # Linear discharge is modulo Defects: checked expressions do not reject
    # otherwise-discharged routines.
    doAssert beforeMove(10 div i)
    doAssert beforeMove(i div -1)
    doAssert beforeMove(10 mod i)
    doAssert beforeMove(u div u)
    doAssert beforeMove(i + i)
    doAssert beforeMove(i - 1)
    doAssert beforeMove(i * 2)
    doAssert beforeMove(-i)
    doAssert beforeMove(succ(i))
    doAssert beforeMove((var x = i; inc x; x))
    doAssert beforeMove(range[0..2](i))
    doAssert beforeMove(int(f))
    doAssert beforeMove(a[i])
    doAssert beforeMove(s[i])
    doAssert beforeMove(s[0])
    doAssert beforeMove(z[i])
    doAssert beforeMove(o[i])
    doAssert beforeMove(s.toOpenArray(0, i).len)
    doAssert beforeMove(v.value)
    doAssert beforeMove(p[])
    doAssert beforeMove(Child(r))
    doAssert beforeMove((target = child; 1))
    doAssert beforeMove(f / f)

    # Assignment destination is still evaluated before RHS for catchable raises:
    doAssert not compiles((
      var dest: array[1, int]
      var t = LinearTicket()
      dest[risky(cond)] = redeem(t)
    ))
    doAssert compiles((
      var dest: array[1, int]
      var t = LinearTicket()
      dest.at(redeem(t)) = risky(cond)
    ))

# Regression: mutating a `var seq[string]` alongside a live linear `sink`
# parameter must also compile and run cleanly on JS without triggering
# `lastOrd(tyString)`.
proc forwardWithLog(t: sink LinearTicket, log: var seq[string]): LinearTicket =
  log.add "forwarded"
  t

proc deferred(d: int, used: var int): int =
  var t = LinearTicket(id: 1)
  defer: used = redeem(t)
  result = 10 div d

proc guarded(s: seq[int], i: int, used: var int): int =
  var t = LinearTicket(id: 2)
  try: result = s[i]
  finally: used = redeem(t)

proc caught(d: int): int =
  var t = LinearTicket(id: 3)
  try: discard 10 div d
  except DivByZeroDefect: discard
  result = redeem(t)

proc store(s: var seq[int], cond: bool) =
  var t = LinearTicket(id: 0)
  s.at(redeem(t)) = risky(cond) + 5

proc testForwardWithLog() =
  var log: seq[string] = @[]
  var tok = LinearTicket(id: 7)
  var fwd = forwardWithLog(tok, log)
  doAssert redeem(fwd) == 7
  doAssert log == @["forwarded"]

testForwardWithLog()

var used = 0
doAssertRaises(DivByZeroDefect): discard deferred(0, used)
doAssert used == 1
doAssertRaises(IndexDefect): discard guarded(@[], 0, used)
doAssert used == 2
doAssert caught(0) == 3
var s = @[0]
store(s, false)
doAssert s == @[5]
doAssertRaises(ValueError): store(s, true)
