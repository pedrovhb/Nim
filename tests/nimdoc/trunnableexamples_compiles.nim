discard """
  cmd: "nim doc --hints:off --doccmd:--hints:off $options $file"
  action: "compile"
  nimoutFull: true
  nimout: '''
EXAMPLE
'''
  joinable: false
"""

type Token = object
  id: int

proc `=copy`(dest: var Token, src: Token) {.error.}
proc consume(t: sink Token) = discard

iterator single*[T](x: T): T =
  runnableExamples:
    from std/strutils import toUpperAscii
    for s in single("example"):
      echo s.toUpperAscii
  yield x

# Inlining the iterator during a compiles probe must keep the example
# separate while still checking moves in the surrounding code.
proc probe*() =
  static:
    doAssert compiles((
      var t = Token()
      for x in single(42):
        discard x
      consume(t)
    ))
    doAssert not compiles((
      var t = Token()
      for x in single(42):
        discard x
      consume(t)
      consume(t)
    ))
