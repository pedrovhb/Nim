proc makeAdder(base: int): proc(x: int): int =
  var state = base
  result = proc(x: int): int =
    state += x
    return state

proc applyTwice(f: proc(x: int): int, v: int): int =
  f(f(v))

proc dbl(x: int): int {.nimcall.} = x * 2

let a1 = makeAdder(10)
let a2 = makeAdder(100)
echo "a1:", a1(5), " ", a1(3)
echo "a2:", a2(20), " ", a2(1)
echo "twice:", applyTwice(proc(x: int): int = x + 4, 10)
let fp: proc(x: int): int {.nimcall.} = dbl
echo "nimcall:", fp(21)
