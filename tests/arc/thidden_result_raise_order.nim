discard """
  matrix: "--mm:orc; --mm:arc; --mm:orc --exceptions:setjmp; --mm:arc --exceptions:setjmp"
  output: '''
caught slicing (inline)
caught slicing (noinline)
caught ordinary raise
caught aliased overwrite preserved
caught managed aliased preserved
caught sink raise preserved
caught array aliased preserved
var return ok: 42
'''
"""

type
  Base = object of RootObj
    x: int
  Sub = object of Base
    y: int

  BaseManaged = object of RootObj
    x: int
    s: string

proc copyBaseInline(b: Base): Base {.inline.} =
  result = b

proc copyBaseNoInline(b: Base): Base {.noinline.} =
  result = b

proc raisingBase(b: Base): Base {.noinline.} =
  if b.x == 1:
    raise newException(ValueError, "boom")
  result = b

proc raisingManaged(b: BaseManaged): BaseManaged {.noinline.} =
  if b.x == 1:
    raise newException(ValueError, "boom managed")
  result = b

proc raisingSink(b: sink Base): Base {.noinline.} =
  if b.x == 1:
    raise newException(ValueError, "boom sink")
  result = b

proc raisingArr(a: array[4, int]): array[4, int] {.noinline.} =
  if a[0] == 1:
    raise newException(ValueError, "boom array")
  result = a

proc getVarBase(b: var Base): var Base {.noinline.} =
  result = b

proc dirtyStack(seed: int): int {.noinline.} =
  var buf: array[32, uint64]
  for i in 0 ..< buf.len:
    buf[i] = 0xDEAD_BEEF_CAFE_BABEu64 xor uint64(seed + i)
  result = int(buf[seed and 31] and 1u64)

proc triggerInline(b: Base): int {.noinline.} =
  let c = copyBaseInline(b)
  c.x

proc triggerNoInline(b: Base): int {.noinline.} =
  let c = copyBaseNoInline(b)
  c.x

proc triggerRaise(b: Base): int {.noinline.} =
  let c = raisingBase(b)
  c.x

proc testAliasedPreservation() =
  var b = Base(x: 1)
  try:
    b = raisingBase(b)
    doAssert false, "expected ValueError"
  except ValueError:
    doAssert b.x == 1, "aliased destination was clobbered on exception"
    echo "caught aliased overwrite preserved"

proc testManagedAliasedPreservation() =
  var b = BaseManaged(x: 1, s: "keep-" & $dirtyStack(11))
  let expected = b.s
  try:
    b = raisingManaged(b)
    doAssert false, "expected ValueError"
  except ValueError:
    doAssert b.x == 1 and b.s == expected
    echo "caught managed aliased preserved"

proc testSinkRaisePreservation() =
  var b = Base(x: 1)
  try:
    b = raisingSink(b)
    doAssert false, "expected ValueError"
  except ValueError:
    doAssert b.x == 1
    echo "caught sink raise preserved"

proc testArrayAliasedPreservation() =
  var a = [1, 2, 3, 4]
  try:
    a = raisingArr(a)
    doAssert false, "expected ValueError"
  except ValueError:
    doAssert a == [1, 2, 3, 4], "array destination clobbered: " & $a
    echo "caught array aliased preserved"

proc testVarReturn() =
  var b = Base(x: 41)
  getVarBase(b).x = 42
  echo "var return ok: ", b.x

var s = Sub(x: 1, y: 2)
discard dirtyStack(3)
try:
  discard triggerInline(s)
  doAssert false, "expected ObjectAssignmentDefect"
except ObjectAssignmentDefect:
  echo "caught slicing (inline)"

discard dirtyStack(5)
try:
  discard triggerNoInline(s)
  doAssert false, "expected ObjectAssignmentDefect"
except ObjectAssignmentDefect:
  echo "caught slicing (noinline)"

discard dirtyStack(7)
try:
  discard triggerRaise(Base(x: 1))
  doAssert false, "expected ValueError"
except ValueError:
  echo "caught ordinary raise"

discard dirtyStack(9)
testAliasedPreservation()

discard dirtyStack(13)
testManagedAliasedPreservation()

discard dirtyStack(15)
testSinkRaisePreservation()

discard dirtyStack(17)
testArrayAliasedPreservation()

testVarReturn()
