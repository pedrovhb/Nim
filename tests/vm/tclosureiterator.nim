discard """
  matrix: "--mm:orc; --mm:refc"
"""

iterator iter*(): int {.closure.} =
  yield 3

static:
  var x = iter
  doAssert not finished(x)
  doAssert x() == 3
  doAssert not finished(x)
  doAssert x() == 0
  doAssert finished(x)
  doAssert x() == 0
  doAssert finished(x)

iterator squares(limit: int): int {.closure.} =
  for i in 0 ..< limit:
    yield i * i

proc counter(start: int): auto =
  iterator next(): int {.closure.} =
    var current = start
    while current < start + 3:
      yield current
      inc current
    return 99
  next

iterator handled(): string {.closure.} =
  try:
    raise newException(ValueError, "outer")
  except ValueError:
    let outer = getCurrentException()
    yield outer.msg
    try:
      raise newException(KeyError, "inner")
    except KeyError:
      let inner = getCurrentException()
      yield inner.msg
      doAssert getCurrentException() == inner
    doAssert getCurrentException() == outer
    yield outer.msg
  finally:
    yield "done"

proc test() =
  var values: seq[int]
  for i in squares(4): values.add i
  doAssert values == @[0, 1, 4, 9]
  for i in squares(0): doAssert false

  let a = counter(10)
  let b = counter(20)
  let alias = a
  doAssert a() == 10
  doAssert b() == 20
  doAssert alias() == 11
  doAssert a() == 12
  doAssert not finished(alias)
  doAssert a() == 99
  doAssert finished(alias)
  doAssert not finished(b)
  for i in b():
    doAssert i == 21
    break
  doAssert not finished(b)
  values.setLen(0)
  for i in b(): values.add i
  doAssert values == @[22]
  doAssert finished(b)

  try:
    raise newException(ValueError, "caller")
  except ValueError:
    let caller = getCurrentException()
    var messages: seq[string]
    for message in handled():
      doAssert getCurrentException() == caller
      messages.add message
    doAssert messages == @["outer", "inner", "outer", "done"]
    doAssert getCurrentException() == caller

static: test()
test()
