discard """
  matrix: "--mm:arc; --mm:orc"
  targets: "c js"
  output: ""
"""

type
  LinA = object
    id: int
    data: string
    nums: seq[int]
  LinB = object
    tag: string
    buf: seq[string]

proc `=copy`(dst: var LinA, src: LinA) {.error: "LinA no copy".}
proc `=destroy`(x: LinA) {.error: "LinA leak".}

proc `=copy`(dst: var LinB, src: LinB) {.error: "LinB no copy".}
proc `=destroy`(x: LinB) {.error: "LinB leak".}

proc makeA(id: int): LinA =
  LinA(id: id, data: "payload-" & $id, nums: @[id, id + 1, id + 2])

proc makeB(tag: string): LinB =
  LinB(tag: tag, buf: @[tag & "-1", tag & "-2"])

proc consumeA(x: sink LinA): int =
  var local = ensureMove(x)
  result = local.id + local.data.len + local.nums.len
  reset(local.data)
  reset(local.nums)
  wasMoved(local)

proc consumeB(x: sink LinB): int =
  var local = ensureMove(x)
  result = local.tag.len + local.buf.len
  reset(local.tag)
  reset(local.buf)
  wasMoved(local)

proc makePair(n: int): (LinA, LinB) =
  (makeA(n), makeB("tag" & $n))

proc makeMixed(n: int): (LinA, string) =
  (makeA(n), "meta-" & $n & "-heap-string-0123456789")

proc makeNested(n: int): (LinA, (LinB, string)) =
  (makeA(n), (makeB("nest" & $n), "inner-heap-0123456789-" & $n))

proc makePlainPair(n: int): (string, seq[int]) =
  ("plain-heap-string-0123456789-" & $n, @[n, n + 1, n + 2, n + 3])

proc unwrapGeneric[T](x: sink T, meta: string): (T, string) =
  (ensureMove(x), meta)

proc runAll(): int =
  let (a1, b1) = makePair(1)
  result += consumeA(a1) + consumeB(b1)

  var (a2, b2) = makePair(2)
  result += consumeA(a2) + consumeB(b2)

  let (a3, meta3) = makeMixed(3)
  result += consumeA(a3) + meta3.len

  let (a4, _) = makeMixed(4)
  result += consumeA(a4)

  let (a5, m5) = unwrapGeneric(makeA(5), "generic-meta-0123456789")
  result += consumeA(a5) + m5.len

  let (a6, (b6, s6)) = makeNested(6)
  result += consumeA(a6) + consumeB(b6) + s6.len

  var p = makePair(7)
  let (a7, b7) = p
  result += consumeA(a7) + consumeB(b7)

  for i in 0 ..< 3:
    var (ai, bi) = makePair(10 + i)
    result += consumeA(ai) + consumeB(bi)

  let (ps1, _) = makePlainPair(8)
  let (_, _) = makePlainPair(9)
  result += ps1.len

  var mp = makePlainPair(10)
  let (ma, mb) = mp
  mp[0] = "mutated-string-0123456789"
  result += ma.len + mb.len + mp[0].len

const vmRes = runAll()
let rtRes = runAll()
doAssert rtRes == vmRes

when not defined(js):
  for _ in 0 ..< 100:
    discard runAll()
  when defined(gcOrc):
    GC_fullCollect()
  let beforeMem = getOccupiedMem()
  for _ in 0 ..< 4000:
    discard runAll()
  when defined(gcOrc):
    GC_fullCollect()
  let afterMem = getOccupiedMem()
  doAssert afterMem <= beforeMem + 4096,
    "Unexpected heap growth: " & $beforeMem & " -> " & $afterMem
