discard """
  output: "true\n@[2]\ntrue\ntrue"
"""

type Foo = ref object
  x: int

var gVm {.compileTime.} = Foo(x: 10)
var gNat {.threadvar.}: Foo
var gVmSeq {.compileTime.} = @[1]
var gNatSeq = @[2]

proc getFoo(): Foo =
  when nimvm: gVm
  else: gNat

proc getSeq(): seq[int] =
  when nimvm: gVmSeq
  else: gNatSeq

proc getFooBlock(): Foo =
  when nimvm:
    Foo(x: 99)
  else:
    block:
      let res = Foo(x: 42)
      res

static:
  doAssert getFoo().x == 10
  doAssert getSeq() == @[1]
  doAssert getFooBlock().x == 99

when isMainModule:
  let f = getFoo()
  echo f.isNil
  echo getSeq()
  let fb = getFooBlock()
  echo (fb.x == 42)
  gNat = Foo(x: 7)
  let f2 = getFoo()
  echo (f2.x == 7)
