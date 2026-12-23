discard """
  targets: "c js"
  matrix: "--mm:arc; --mm:orc"
"""

type
  Box = object
    a, b: string

  Inner = object
    label: string

  Outer = object
    inner: Inner

  Token = object
    id: string
    tags: seq[string]

  BigBox = object
    head: string
    pad: array[9000, int64]
    tail: string

proc `=copy`(dst: var Token; src: Token) {.error.}

proc getA(x: Box): lent string = x.a
proc getB(x: Box): lent string = x.b
proc getInner(o: Outer): lent Inner = o.inner
proc getLabel(i: Inner): lent string = i.label
proc getId(t: Token): lent string = t.id
proc getTags(t: Token): lent seq[string] = t.tags
proc getRefA(x: ref Box): lent string = x.a
proc getSelfInt(x: int): lent int = x
proc getFirst(xs: openArray[string]): lent string = xs[0]
proc getHead(b: BigBox): lent string = b.head
proc getTail(b: BigBox): lent string = b.tail

proc runAll(): string =
  let x = Box(a: "alpha", b: "beta")
  let y = Box(a: "gamma", b: "delta")
  doAssert Box(a: "alpha", b: "beta").getA != Box(a: "gamma", b: "delta").getA
  doAssert Box(a: "alpha", b: "beta").getA == Box(a: "alpha", b: "z").getA
  let cat = x.getA & "|" & x.getB & "|" & y.getA & "|" & y.getB
  doAssert cat == "alpha|beta|gamma|delta"

  # Chained lent getters on locals and rvalues
  let o1 = Outer(inner: Inner(label: "one"))
  let o2 = Outer(inner: Inner(label: "two"))
  doAssert o1.getInner.getLabel != o2.getInner.getLabel
  doAssert o1.getInner.getLabel & "/" & o2.getInner.getLabel == "one/two"
  doAssert Outer(inner: Inner(label: "r1")).getInner.getLabel !=
           Outer(inner: Inner(label: "r2")).getInner.getLabel

  # Non-copyable object with multiple lent getters in one expression
  let tok = Token(id: "tok1", tags: @["t0", "t1"])
  let tokDesc = tok.getId & "#" & $tok.getTags.len & ":" & tok.getTags[0]
  doAssert tokDesc == "tok1#2:t0"

  # Indirect proc call
  let fn: proc (b: Box): lent string {.nimcall.} = getA
  doAssert fn(x) & "," & fn(y) == "alpha,gamma"

  # Scalar, ref, openArray receivers
  let n1 = 11
  let n2 = 22
  doAssert getSelfInt(n1) == 11 and getSelfInt(n2) == 22
  doAssert getSelfInt(100) != getSelfInt(200)
  var r1 = new(Box); r1.a = "ra"; r1.b = "rb"
  var r2 = new(Box); r2.a = "rc"; r2.b = "rd"
  doAssert r1.getRefA & ":" & r2.getRefA == "ra:rc"
  let arr = ["first", "second"]
  doAssert getFirst(arr) == "first"

  # Loop over rvalue receivers
  var acc = ""
  for i in 0..2:
    let b = Box(a: "k" & $i, b: "v" & $i)
    if acc.len > 0: acc.add ";"
    acc.add b.getA & "=" & b.getB
  doAssert acc == "k0=v0;k1=v1;k2=v2"

  # Big object (> 64 KiB BoxThreshold in VM)
  var big1: BigBox
  big1.head = "h1"; big1.tail = "t1"
  var big2: BigBox
  big2.head = "h2"; big2.tail = "t2"
  doAssert big1.getHead & ":" & big2.getTail == "h1:t2"

  cat & "|" & tokDesc & "|" & acc

const vmRes = runAll()
let rtRes = runAll()
doAssert vmRes == rtRes
doAssert vmRes == "alpha|beta|gamma|delta|tok1#2:t0|k0=v0;k1=v1;k2=v2"
