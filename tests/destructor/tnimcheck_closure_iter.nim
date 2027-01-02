discard """
  cmd: "nim check --hints:off $options $file"
  matrix: "--mm:arc; --mm:orc"
  action: "compile"
"""

# Regression test: `nim check` runs `runCheckDestructors`, which previously
# called `idGeneratorFromModule(m)` per routine and reset `symId` back to
# `m.itemId.item`. Newly minted closure-iterator / lambda-lifting symbols then
# collided with existing frontend `itemId`s in `d.capturedVars`, causing
# `Error: internal error: not part of closure object type` or
# `lowerings.nim: v.kind != skField [AssertionDefect]`.

proc outerCaptureTryFinally(a, b, c, d: string) =
  let make = proc(): iterator(): int {.closure.} =
    iterator body(): int {.closure.} =
      try:
        var x = a & b
        yield 1
        var y = c & d
        yield 2
        discard x & y
      finally:
        discard
    result = body
  let it = make()
  discard it()

type
  LinTok = object
    id: int

proc `=copy`(dst: var LinTok; src: LinTok) {.error: "LinTok cannot be copied".}
proc `=destroy`(x: LinTok) {.error: "LinTok leak".}

proc consume(x: sink LinTok): int =
  result = x.id
  wasMoved(x)

proc secondRoutineWithLoopAndBlock(prefix, suffix: string) =
  let make = proc(): iterator(): string {.closure.} =
    iterator body(): string {.closure.} =
      for i in 0 ..< 3:
        try:
          var label = prefix & $i
          yield label
          var discharged: int
          block:
            var tok = LinTok(id: i)
            discharged = consume(ensureMove(tok))
          yield label & suffix & $discharged
        except CatchableError:
          discard
        finally:
          discard
    result = body
  let it = make()
  discard it()

proc genericNestedIter[T](x, y: T; tag: string) =
  let make = proc(): iterator(): string {.closure.} =
    iterator body(): string {.closure.} =
      try:
        var s = tag & $x
        yield s
        s.add $y
        yield s
      finally:
        discard
    result = body
  let it = make()
  discard it()

outerCaptureTryFinally("a", "b", "c", "d")
secondRoutineWithLoopAndBlock("p", "s")
genericNestedIter(1, 2, "int:")
genericNestedIter("x", "y", "str:")
