type
  Small = object
    x, y: int32
  Med = object
    a, b: int64
  Big = object
    a, b, c, d: int64
  Kind = enum
    kInt, kPair, kEmpty
  Variant = object
    case kind: Kind
    of kInt:
      ival: int
    of kPair:
      p1, p2: int64
    of kEmpty:
      discard

proc makeSmall(x, y: int32): Small = Small(x: x, y: y)
proc sumSmall(s: Small): int32 = s.x + s.y
proc makeMed(a, b: int64): Med = Med(a: a, b: b)
proc sumMed(m: Med): int64 = m.a + m.b
proc makeBig(v: int64): Big = Big(a: v, b: v+1, c: v+2, d: v+3)
proc sumBig(b: Big): int64 = b.a + b.b + b.c + b.d
proc mutateBig(b: var Big, delta: int64) =
  b.a += delta
  b.d += delta * 2
proc makePair(x: int): (int, int) = (x * 2, x * 3)

var s = makeSmall(10, 25)
var m = makeMed(100, 200)
var bg = makeBig(10)
mutateBig(bg, 5)
let (p1, p2) = makePair(7)
echo "small=", sumSmall(s), " med=", sumMed(m), " big=", sumBig(bg), " pair=", p1, ":", p2

var arr: array[5, int] = [2, 4, 6, 8, 10]
var tot = 0
for i in 0..4: tot += arr[i]
echo "arr=", tot

var v1 = Variant(kind: kInt, ival: 42)
var v2 = Variant(kind: kPair, p1: 11, p2: 22)
var v3 = Variant(kind: kEmpty)
for v in [v1, v2, v3]:
  case v.kind
  of kInt: echo "vInt:", v.ival
  of kPair: echo "vPair:", v.p1 + v.p2
  of kEmpty: echo "vEmpty"
