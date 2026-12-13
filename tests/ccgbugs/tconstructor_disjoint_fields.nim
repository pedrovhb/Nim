discard """
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: "ok"
"""

# A sibling may need staging without forcing a stack copy of a.data.
type
  Data = array[16 * 1024 * 1024, byte]
  A = object
    data: Data
  Pair = object
    x, y: int
  B = object
    data: Data
    pair: Pair
  Counter = object
    n: int
  C = object
    data: Data
    x: int

proc withParam(a: A, b: var B, pair: Pair) =
  b = B(data: a.data, pair: pair)  # #26923

func bump(c: var Counter): int =
  inc c.n
  c.n

proc withVar(a: A, b: var C, c: var Counter) =
  b = C(data: a.data, x: bump(c))  # #26925

func touch(p: var Pair) = inc p.y

template makePair(n: int): Pair =
  var tmp = Pair(x: n)
  tmp.touch()
  tmp

proc withLocal(a: A, b: var B, n: int) =
  b = B(data: a.data, pair: makePair(n))  # #26926

let a = new A
let b = new B
let c = new C
var counter: Counter
a.data[7] = 3
b.pair = Pair(x: 4, y: 5)
withParam(a[], b[], b.pair)
doAssert b.data[7] == 3 and b.pair == Pair(x: 4, y: 5)
withVar(a[], c[], counter)
doAssert c.data[7] == 3 and c.x == 1 and counter.n == 1
a.data[7] = 6
withLocal(a[], b[], 8)
doAssert b.data[7] == 6 and b.pair == Pair(x: 8, y: 1)
echo "ok"
