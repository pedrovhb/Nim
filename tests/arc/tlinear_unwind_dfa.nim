discard """
  matrix: "--mm:orc; --mm:arc"
  output: "ok"
"""

# Tests for W-2:
# 1. `isUnwinding()` and `isUnwindingDefect()` under --exceptions:goto (ORC & ARC)
# 2. `try ... except` DFA awareness of `{.raises: [].}` linear discharge calls

type
  RngKeyLeakDefect = object of Defect
  RngKey = object
    id: int
    alive: bool

proc `=copy`(dst: var RngKey, src: RngKey) {.error: "RngKey cannot be copied".}

var destroyedDuringUnwind = 0
var destroyedDuringDefect = 0

proc `=destroy`(k: RngKey) {.raises: [].} =
  if k.alive:
    if isUnwinding():
      inc destroyedDuringUnwind
    if isUnwindingDefect():
      inc destroyedDuringDefect
      return
    raise newException(RngKeyLeakDefect, "RngKey leaked: id=" & $k.id)

proc newKey(id: int): RngKey {.raises: [].} =
  RngKey(id: id, alive: true)

proc discardKey(k: sink RngKey) {.raises: [].} =
  var tmp = k
  tmp.alive = false
  wasMoved(tmp)

proc consumeKey(k: sink RngKey): int {.raises: [].} =
  result = k.id
  var tmp = k
  tmp.alive = false
  wasMoved(tmp)

# Pure `func` check: `isUnwinding()` and `isUnwindingDefect()` are `{.noSideEffect, raises: [].}`
func pureCheck(): (bool, bool) =
  (isUnwinding(), isUnwindingDefect())

static:
  doAssert not isUnwinding()
  doAssert not isUnwindingDefect()

doAssert pureCheck() == (false, false)

# 1a. Normal leak still raises RngKeyLeakDefect
block normalLeak:
  var caughtLeak = false
  try:
    proc leakOne() =
      var k = newKey(1)
      discard k.id
    leakOne()
  except RngKeyLeakDefect:
    caughtLeak = true
  doAssert caughtLeak

# 1b. `doAssert` before consuming `RngKey` surfaces AssertionDefect (not masked!)
block defectNotMasked:
  destroyedDuringDefect = 0
  var caughtAssert = false
  var caughtLeak = false
  try:
    proc assertWithLiveKey(ok: bool, raiseCatchable: bool) =
      var k = newKey(2)
      if raiseCatchable:
        raise newException(ValueError, "unreachable in this test")
      doAssert ok, "real assertion failure"
      discardKey(k)
    assertWithLiveKey(false, false)
  except AssertionDefect:
    caughtAssert = true
    # Inside `except`, unwinding has stopped!
    doAssert not isUnwinding()
    doAssert not isUnwindingDefect()
  except RngKeyLeakDefect:
    caughtLeak = true
  doAssert caughtAssert
  doAssert not caughtLeak
  doAssert destroyedDuringDefect == 1

# 1c. `doAssert` with a raising `finally` (forces oldNimErrFin save/clear path)
block defectWithRaisingFinally:
  destroyedDuringDefect = 0
  var finRan = false
  proc maybeRaise(flag: bool) =
    if flag: raise newException(ValueError, "never")
  var caughtAssert = false
  try:
    proc inner() =
      var k = newKey(3)
      try:
        doAssert false, "inner assertion"
        discardKey(k)
      finally:
        maybeRaise(false)
        doAssert isUnwinding()
        doAssert isUnwindingDefect()
        finRan = true
    inner()
  except AssertionDefect:
    caughtAssert = true
  doAssert caughtAssert
  doAssert finRan
  doAssert destroyedDuringDefect == 1

# 1d. CatchableError unwind: `isUnwinding() == true`, `isUnwindingDefect() == false`
block catchableUnwind:
  var sawUnwindInFinally = false
  var sawDefectInFinally = true
  var sawUnwindInExcept = true
  var leakInsideExcept = false
  try:
    try:
      raise newException(ValueError, "recoverable")
    finally:
      sawUnwindInFinally = isUnwinding()
      sawDefectInFinally = isUnwindingDefect()
  except ValueError:
    sawUnwindInExcept = isUnwinding()
    # Leaking a fresh RngKey inside `except` MUST still raise RngKeyLeakDefect
    try:
      proc leakInExcept() =
        var k = newKey(4)
        discard k.id
      leakInExcept()
    except RngKeyLeakDefect:
      leakInsideExcept = true
  doAssert sawUnwindInFinally
  doAssert not sawDefectInFinally
  doAssert not sawUnwindInExcept
  doAssert leakInsideExcept

# 1e. Re-raise inside `except` sets `isUnwinding()` back to `true`
block reraiseUnwind:
  var sawOnReraise = false
  try:
    try:
      raise newException(ValueError, "boom")
    except ValueError:
      doAssert not isUnwinding()
      try:
        raise
      finally:
        sawOnReraise = isUnwinding()
  except ValueError:
    doAssert not isUnwinding()
  doAssert sawOnReraise

# 2. `try ... except` DFA awareness of `{.raises: [].}` linear discharge calls
type
  EventToken = object
    id: int

proc `=copy`(dst: var EventToken, src: EventToken) {.error: "EventToken cannot be copied".}
proc `=destroy`(x: EventToken) {.error: "EventToken must be discharged".}

proc dischargeToken(t: sink EventToken): int {.raises: [].} =
  result = t.id
  wasMoved(t)

proc risky(fail: bool): int =
  if fail: raise newException(ValueError, "failed")
  result = 10

proc tryDischargeValueError(fail: bool): int =
  var k = newKey(10)
  var tok = EventToken(id: 20)
  try:
    let x = risky(fail)
    result = x + consumeKey(k) + dischargeToken(tok)
  except ValueError:
    discardKey(k)
    result = -dischargeToken(tok)

proc tryDischargeCatchable(fail: bool): int =
  var tok = EventToken(id: 30)
  try:
    let x = risky(fail)
    result = x + dischargeToken(tok)
  except CatchableError:
    result = -dischargeToken(tok)

proc tryDischargeBareExcept(fail: bool): int =
  var tok = EventToken(id: 40)
  try:
    let x = risky(fail)
    result = x + dischargeToken(tok)
  except:
    result = -dischargeToken(tok)

doAssert tryDischargeValueError(false) == 40
doAssert tryDischargeValueError(true) == -20
doAssert tryDischargeCatchable(false) == 40
doAssert tryDischargeCatchable(true) == -30
doAssert tryDischargeBareExcept(false) == 50
doAssert tryDischargeBareExcept(true) == -40

# Negative compile-time checks:
static:
  # Raising call AFTER discharge inside `try` must STILL be rejected!
  doAssert not compiles((proc(fail: bool): int =
    var tok = EventToken(id: 1)
    try:
      let r = dischargeToken(tok)
      result = r + risky(fail)
    except ValueError:
      result = dischargeToken(tok)
  ))

  # Explicit `except Defect:` stays conservative for `{.raises: [].}` calls inside `try`
  doAssert not compiles((proc(): int =
    var tok = EventToken(id: 1)
    try:
      result = dischargeToken(tok)
    except Defect:
      result = dischargeToken(tok)
  ))

  # `try ... finally` where `finally` also reads `tok` must STILL be rejected
  doAssert not compiles((proc(): int =
    var tok = EventToken(id: 1)
    try:
      result = dischargeToken(tok)
    finally:
      discard dischargeToken(tok)
  ))

echo "ok"
