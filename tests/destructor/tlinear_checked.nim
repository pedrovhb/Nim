discard """
  matrix: "--mm:arc; --mm:orc"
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
           o: openArray[int], target: var BaseValue, child: DerivedValue) =
  static:
    doAssert not beforeMove(10 div i)
    doAssert not beforeMove(i div -1)
    doAssert not beforeMove(10 mod i)
    doAssert not beforeMove(u div u)
    doAssert not beforeMove(i + i)
    doAssert not beforeMove(i - 1)
    doAssert not beforeMove(i * 2)
    doAssert not beforeMove(-i)
    doAssert not beforeMove(succ(i))
    doAssert not beforeMove((var x = i; inc x; x))
    doAssert not beforeMove(range[0..2](i))
    doAssert not beforeMove(int(f))
    doAssert not beforeMove(a[i])
    doAssert not beforeMove(s[i])
    doAssert not beforeMove(s[0])
    doAssert not beforeMove(z[i])
    doAssert not beforeMove(o[i])
    doAssert not beforeMove(s.toOpenArray(0, i).len)
    doAssert not beforeMove(v.value)
    doAssert not beforeMove(p[])
    doAssert not beforeMove(Child(r))
    doAssert not beforeMove((target = child; 1))

    doAssert beforeMove(i div 2)
    doAssert beforeMove(i div d)
    doAssert beforeMove(i + 0)
    doAssert beforeMove(j * 2)
    doAssert beforeMove(u + 1)
    doAssert beforeMove(int8(j))
    doAssert beforeMove(a[1])
    doAssert beforeMove(a[j])
    doAssert beforeMove(a.toOpenArray(0, 2).len)
    doAssert beforeMove((i, s)[0])
    doAssert beforeMove(f / f)
    doAssert compiles((
      var t = LinearTicket(id: s[i]) # no ticket yet on failure
      discard redeem(t)
    ))
    doAssert compiles((
      var t = LinearTicket()
      discard s[redeem(t)] # the move precedes the check
    ))
    doAssert not compiles((
      var dest: array[1, int]
      var t = LinearTicket()
      dest[i] = redeem(t) # the check precedes the move
    ))
    doAssert compiles((
      var dest: array[1, int]
      var t = LinearTicket()
      dest.at(redeem(t)) = 10 div i # the destination is evaluated first
    ))
    doAssert compiles((
      var t = LinearTicket()
      {.push checks: off.}
      discard 10 div i
      discard int8(i)
      discard s[i]
      discard v.value
      {.pop.}
      discard redeem(t)
    ))
    doAssert not compiles((
      var t = LinearTicket()
      {.push overflowChecks: off.}
      discard i + i
      {.pop.}
      discard 10 div i
      discard redeem(t)
    ))

{.push overflowChecks: off.}
proc unchecked(d: int): int =
  var t = LinearTicket()
  result = 10 div d
  discard redeem(t)
{.pop.}

proc uncheckedIndex(s: seq[int], i: int): int =
  {.push boundChecks: off.}
  block:
    var t = LinearTicket()
    result = s[i]
    discard redeem(t)
  {.pop.}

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

proc store(s: var seq[int], d: int) =
  var t = LinearTicket(id: 0)
  s.at(redeem(t)) = 10 div d

doAssert unchecked(2) == 5
doAssert uncheckedIndex(@[42], 0) == 42
var used = 0
doAssertRaises(DivByZeroDefect): discard deferred(0, used)
doAssert used == 1
doAssertRaises(IndexDefect): discard guarded(@[], 0, used)
doAssert used == 2
doAssert caught(0) == 3
var s = @[0]
store(s, 2)
doAssert s == @[5]
doAssertRaises(DivByZeroDefect): store(s, 0)
