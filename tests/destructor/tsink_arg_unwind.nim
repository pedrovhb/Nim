discard """
  matrix: "--mm:arc --exceptions:goto; --mm:orc --exceptions:setjmp; --mm:arc -d:useMalloc; --mm:orc -d:useMalloc"
  targets: "c js"
  output: ""
"""

type
  Payload = object
    id: int
    counter: ptr int
  Pair = object
    a, b: Payload
  RefPair = ref object
    a, b: Payload

proc `=destroy`(p: var Payload) =
  if p.id != 0 and p.counter != nil:
    inc p.counter[]

proc `=copy`(dst: var Payload; src: Payload) =
  if dst.id != 0 and dst.counter != nil:
    inc dst.counter[]
  dst.id = src.id
  dst.counter = src.counter

proc makePayload(id: int, c: ptr int): Payload {.raises: [].} =
  Payload(id: id, counter: c)

proc boom(): int = raise newException(ValueError, "boom")
proc boomP(): Payload = raise newException(ValueError, "boomP")
proc take(p: sink Payload, x: int) = discard
proc take2(a, b: sink Payload) = discard
proc takePair(p: sink Pair) = discard
proc takeArr(a: sink array[2, Payload]) = discard
proc takeSeq(s: sink seq[Payload]) = discard
proc takeTup(t: sink (Payload, Payload)) = discard
proc takeRef(r: sink RefPair) = discard
proc takeMixed(p: sink Payload, v: var int, oa: openArray[int], x: int) =
  v += oa.len
proc slot(s: var seq[int], i: int): var int = s[i]

proc mutateAndMaybeFail(s: var string, fail: bool): int =
  s = newString(200)
  for i in 0..<200: s[i] = 'Z'
  if fail: raise newException(ValueError, "boom")
  42

proc takeWithBorrowed(a: sink Payload; b: string; c: int): int =
  doAssert b == "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
  a.id + b.len + c

proc takeWithNonSinkOwned(a: sink Payload; b: Payload; c: int): int =
  a.id + b.id + c

proc runAll() =
  var destroyed = 0
  let p = addr destroyed

  destroyed = 0
  try: take(makePayload(1, p), boom())
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try:
    var s = Payload(id: 2, counter: p)
    take(s, boom())
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try: take(Payload(id: 3, counter: p), boom())
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try: take2(makePayload(4, p), boomP())
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try: takePair(Pair(a: makePayload(5, p), b: boomP()))
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try: takeArr([makePayload(6, p), boomP()])
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try: takeSeq(@[makePayload(7, p), boomP()])
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try: takeTup((makePayload(8, p), boomP()))
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try:
    let r = RefPair(a: makePayload(9, p), b: boomP())
    discard r
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try: takeRef(RefPair(a: makePayload(10, p), b: boomP()))
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try:
    var arr = @[10, 20, 30]
    takeMixed(makePayload(11, p), arr[boom()], arr.toOpenArray(0, 1), 1)
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try:
    var arr = @[10, 20, 30]
    takeMixed(makePayload(12, p), arr[0], arr.toOpenArray(0, boom()), 1)
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  try:
    var arr = @[10, 20, 30]
    takeMixed(makePayload(13, p), slot(arr, boom()), arr.toOpenArray(0, 1), 1)
  except ValueError: discard
  doAssert destroyed == 1

  destroyed = 0
  block:
    var arr = @[10, 20, 30]
    takeMixed(makePayload(14, p), slot(arr, 1), arr.toOpenArray(0, 1), 1)
    doAssert arr[1] == 22
  doAssert destroyed == 1

  # Non-sink borrowed string mutated by later raising arg must be copied cleanly.
  destroyed = 0
  var txt = newString(50)
  for i in 0..<50: txt[i] = 'A'
  doAssert takeWithBorrowed(makePayload(15, p), txt, mutateAndMaybeFail(txt, false)) == 15 + 50 + 42
  doAssert destroyed == 1

  destroyed = 0
  var txt2 = newString(50)
  for i in 0..<50: txt2[i] = 'A'
  try:
    discard takeWithBorrowed(makePayload(16, p), txt2, mutateAndMaybeFail(txt2, true))
  except ValueError: discard
  doAssert destroyed == 1

  # Non-sink owning intermediate expressions across unwind.
  destroyed = 0
  block:
    var dummy = ""
    var own = makePayload(17, p)
    try:
      discard takeWithNonSinkOwned(makePayload(18, p),
        (if false: own else: makePayload(19, p)),
        mutateAndMaybeFail(dummy, true))
    except ValueError: discard
    doAssert destroyed == 2
  doAssert destroyed == 3

static:
  runAll()
runAll()
