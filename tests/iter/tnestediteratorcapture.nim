discard """
  action: run
  targets: "c cpp"
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

proc makeFactory(limit: int): auto =
  iterator numbers(): int =
    for x in 1 .. limit:
      yield x
  proc factory(): auto {.closure.} =
    iterator produce(): int {.closure.} =
      for x in numbers():
        yield x
    produce
  factory

let factory = makeFactory(4)
let other = makeFactory(2)
for pass in 1 .. 2:
  let produce = factory()
  var total = 0
  for x in produce(): total += x
  doAssert total == 10
  let shorter = other()
  total = 0
  for x in shorter(): total += x
  doAssert total == 3

block partialTraversal:
  for pass in 1 .. 2:
    let produce = factory()
    for x in produce():
      doAssert x == 1
      break

block mutableCapture:
  proc run() =
    var limit = 2
    iterator numbers(): int {.closure.} =
      for x in 1 .. limit:
        yield x
    iterator produce(): int {.closure.} =
      for x in numbers():
        yield x
    var total = 0
    for x in produce():
      total += x
      if x == 1: limit = 3
    doAssert total == 6
  run()
