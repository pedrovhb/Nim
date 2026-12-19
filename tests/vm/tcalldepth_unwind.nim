discard """
  output: "callDepth unwind tests passed"
"""

## Regression test for VM `callDepth` leaks across exception unwinding.
## Default `maxCallDepthVM` is 2000; each case exceeds 2000 unwound frames.

proc raiseOne() =
  raise newException(ValueError, "one")

proc raiseWithFinally(counter: var int) =
  try:
    raiseOne()
  finally:
    inc counter

proc level3() =
  raise newException(ValueError, "deep")

proc level2(finCount: var int) =
  try:
    level3()
  finally:
    inc finCount

proc level1(finCount: var int) =
  level2(finCount)

proc nestedTryCatch(depth: int; finCount: var int): int =
  try:
    try:
      if depth > 0:
        return nestedTryCatch(depth - 1, finCount)
      raiseOne()
    except KeyError:
      return -1
    finally:
      inc finCount
  except ValueError:
    return 1

proc returnFromFinally(): int =
  try:
    raiseOne()
  finally:
    return 7

proc raiseFromFinally() =
  try:
    raiseOne()
  finally:
    raise newException(KeyError, "from-finally")

proc runAll() =
  # 1. Single-frame raise + catch (> 2500 iterations, without and with finally)
  var caught = 0
  for i in 0..<2600:
    try:
      raiseOne()
    except ValueError:
      inc caught
  doAssert caught == 2600

  var finCount = 0
  caught = 0
  for i in 0..<2600:
    try:
      raiseWithFinally(finCount)
    except ValueError:
      inc caught
  doAssert caught == 2600
  doAssert finCount == 2600

  # 2. Multi-frame unwind (3 nested procs * 1000 iterations = 3000 frames > 2000)
  finCount = 0
  caught = 0
  for i in 0..<1000:
    try:
      level1(finCount)
    except ValueError:
      inc caught
  doAssert caught == 1000
  doAssert finCount == 1000

  # 3. Nested try/except/finally across multiple frames
  finCount = 0
  var total = 0
  for i in 0..<900:
    total += nestedTryCatch(3, finCount)
  doAssert total == 900
  doAssert finCount == 900 * 4

  # 4. Early return from finally while deeper frame is suspended above it
  when nimvm:
    var retSum = 0
    for i in 0..<2600:
      retSum += returnFromFinally()
    doAssert retSum == 2600 * 7

  # 5. Raise inside finally while deeper frame is suspended above it
  caught = 0
  for i in 0..<2600:
    try:
      raiseFromFinally()
    except CatchableError:
      inc caught
  doAssert caught == 2600

static:
  runAll()

runAll()
echo "callDepth unwind tests passed"
