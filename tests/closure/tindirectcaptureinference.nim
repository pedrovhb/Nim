discard """
  action: run
  targets: "c cpp"
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

type Holder[F] = object
  callback: F

block siblingCall:
  proc makeHolder(value: int): auto =
    proc read(): int = value
    proc indirect(): int = read()
    Holder[typeof(indirect)](callback: indirect)
  let first = makeHolder(42)
  let second = makeHolder(7)
  doAssert first.callback() == 42
  doAssert second.callback() == 7
  doAssert first.callback() == 42

block siblingValue:
  proc makeFactory(value: string): auto =
    proc read(): string = value
    proc factory(): auto = read
    factory
  let factory = makeFactory("captured")
  doAssert factory()() == "captured"

block explicitCapturingIterator:
  proc makeReader(value: int): auto =
    iterator values(): int {.closure.} = yield value
    proc read(): int =
      for x in values(): result += x
    Holder[typeof(read)](callback: read)
  doAssert makeReader(9).callback() == 9

block statelessIterator:
  proc makeReader(): proc(): int {.nimcall.} =
    iterator values(): int {.closure.} = yield 1
    proc read(): int =
      for x in values(): result += x
    read
  doAssert makeReader()() == 1

type View[S] = object
  source: S
proc wrap[S](source: S): View[S] = View[S](source: source)

template fromIterator(expression: untyped): untyped =
  block:
    proc factory(): auto =
      iterator produce(): auto {.closure.} =
        for x in expression:
          yield x
      produce
    Holder[typeof(factory)](callback: factory)

iterator items[F](source: Holder[F]): auto =
  let produce = source.callback()
  for x in produce(): yield x

iterator items[S](view: View[S]): auto =
  for x in view.source: yield x

proc sum[S](source: S): int =
  for x in source: result += x

proc makeSource(limit: int): auto =
  iterator numbers(): int =
    for x in 1 .. limit:
      yield x
  fromIterator(numbers()).wrap()

block iteratorFactory:
  let source = makeSource(4)
  for pass in 1 .. 2:
    doAssert source.sum() == 10
