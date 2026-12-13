discard """
  matrix: "--mm:refc; --mm:arc; --mm:orc -d:release; --backend:cpp --mm:orc"
  output: "ok"
"""

# The old contents must be available while evaluating the entire RHS.
# These calls and writes also have to retain their source order.
type
  Source = object
    x: int
  Managed = object
    items: seq[int]
    x, y: int

func bump(p: var Source): int =
  inc p.x
  p.x

proc replace(p: var Source, dst: var Managed) =
  # Under ARC/ORC the implicit sink stages the calls before destroying dst.
  dst = Managed(items: @[1], x: p.x, y: bump(p))

type
  Two = array[2, int]
  Pair = tuple[x, y: int]

proc reverse(dst: var Two, src: ptr Two) =
  dst = [src[][1], src[][0]]

proc reverse(dst: var Pair, src: ptr Pair) =
  dst = (x: src.y, y: src.x)

var escaped: ptr Two
proc readFirst(): int = escaped[][0]

proc test() =
  var p = Source(x: 1)
  var dst = Managed(items: @[0])
  replace(p, dst)
  doAssert dst.items == @[1] and dst.x == 1 and dst.y == 2
  doAssert p.x == 2

  var a = [1, 2]
  a = [a[1], a[0]]
  doAssert a == [2, 1]
  reverse(a, addr a)
  doAssert a == [1, 2]
  var pair = (x: 1, y: 2)
  reverse(pair, addr pair)
  doAssert pair == (2, 1)
  escaped = addr a
  a = [5, readFirst()]
  escaped = nil
  doAssert a == [5, 1]
  var b = [3, 4]
  b = [b[1], (inc p.x; b[0] + p.x)]
  doAssert b == [4, 6] and p.x == 3
  var indices = [0, 1]
  let other = [42, 43]
  indices = [1, other[indices[0]]]
  doAssert indices == [1, 42]

test()
echo "ok"
