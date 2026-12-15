discard """
  action: run
"""

type Vec[N: static[int]] = object
  dummy: int

proc fDivZero[N: static[int]](v: Vec[N div 0]): int = N
proc fMulNegOne[N: static[int]](v: Vec[N * -1]): int = N
proc fDivLowNegOne[N: static[int]](v: Vec[low(int) div N]): int = N
proc fDivOverflow[N: static[int]](v: Vec[N div (1 shl 60)]): int = N
proc fNegLow[N: static[int]](v: Vec[-N]): int = N
proc fAddOverflow[N: static[int]](v: Vec[N + high(int)]): int = N
proc fSubOverflow[N: static[int]](v: Vec[N - high(int)]): int = N
proc fGoodDiv[N: static[int]](v: Vec[N div 2]): int = N

var v4: Vec[4]
var vMin: Vec[low(int)]
var vNeg1: Vec[-1]
var vBig: Vec[1 shl 20]
var vPos1: Vec[1]

static:
  doAssert not compiles(fDivZero(v4))
  doAssert not compiles(fMulNegOne(vMin))
  doAssert not compiles(fDivLowNegOne(vNeg1))
  doAssert not compiles(fDivOverflow(vBig))
  doAssert not compiles(fNegLow(vMin))
  doAssert not compiles(fAddOverflow(vNeg1))
  doAssert not compiles(fSubOverflow(vPos1))

doAssert fGoodDiv(v4) == 8
