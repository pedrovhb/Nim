discard """
  cmd: "nim check --errorMax:0 --hints:off $options $file"
  matrix: "--mm:arc; --mm:orc"
  action: "reject"
  nimoutFull: true
  nimout: '''
tnimcheck_closure_iter_err.nim(25, 15) Error: '=destroy' is not available for type <LinTok>; routine: body; LinTok leak
'''
"""

type
  LinTok = object
    id: int

proc `=copy`(dst: var LinTok; src: LinTok) {.error: "LinTok cannot be copied".}
proc `=destroy`(x: LinTok) {.error: "LinTok leak".}

# Ensure `nim check` still checks destructors inside nested closure iterators.
proc outerLeakingBlock(a, b, c, d: string) =
  let make = proc(): iterator(): int {.closure.} =
    iterator body(): int {.closure.} =
      try:
        var x = a & b
        block:
          var leaked = LinTok(id: 1)
          discard leaked.id
        yield 1
        var y = c & d
        yield 2
        discard x & y
      finally:
        discard
    result = body
  let it = make()
  discard it()

outerLeakingBlock("a", "b", "c", "d")
