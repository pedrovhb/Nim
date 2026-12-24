discard """
  matrix: "--mm:orc --exceptions:goto; --mm:arc --exceptions:goto"
  output: '''
managed-obj:ok
array-str:ok
tuple-seq:ok
sum-type:ok
ref-obj-slice:ok
indirect-closure:ok
sink-params:ok
scalar-observable:ok
'''
"""

# Systematic stress test for ccgcalls / cgen hidden-Result, raiseExit ordering,
# observable store preservation, indirect proc-var / closure calls, and sink
# parameter lifetime under --mm:orc and --mm:arc with --exceptions:goto.

type
  ManagedObj = object
    id: int
    name: string
    data: seq[int]

  StrArr = array[4, string]
  TupSeq = tuple[a: int, b: seq[int]]
  SumVal = object
    case
    of SumInt:
      iv: int
    of SumStr:
      sv: string
    of SumSeq:
      qv: seq[int]

  BaseObj = object of RootObj
    x: int
    tag: string
  SubObj = object of BaseObj
    y: int
    extra: seq[int]

  BaseRef = ref object of RootObj
    id: int
    label: string
  SubRef = ref object of BaseRef
    detail: seq[int]

  Tracked = object
    id: int
    payload: string

var trackedDestroys = 0

proc `=destroy`(t: Tracked) =
  if t.id != 0:
    inc trackedDestroys
  `=destroy`(t.payload)

proc `=copy`(dst: var Tracked, src: Tracked) =
  if dst.id != 0:
    inc trackedDestroys
  dst.id = src.id
  dst.payload = src.payload

proc `=sink`(dst: var Tracked, src: Tracked) =
  if dst.id != 0:
    inc trackedDestroys
  dst.id = src.id
  dst.payload = src.payload

proc failWith(msg: string) {.noinline.} =
  raise newException(ValueError, msg)

# 1. Managed object (hidden Result)
proc makeManaged(cur: ManagedObj, shouldRaise: bool): ManagedObj {.nimcall.} =
  if shouldRaise: failWith("managed")
  result = ManagedObj(id: cur.id + 1, name: cur.name & "!", data: cur.data & @[9])

proc makeManagedFresh(shouldRaise: bool): ManagedObj {.noinline.} =
  if shouldRaise: failWith("managed-fresh")
  result = ManagedObj(id: 77, name: "fresh", data: @[7, 7])

proc testManagedObj() =
  var m = ManagedObj(id: 10, name: "orig", data: @[1, 2, 3])
  try:
    m = makeManaged(m, true)
    doAssert false
  except ValueError:
    doAssert m.id == 10 and m.name == "orig" and m.data == @[1, 2, 3]

  try:
    m = makeManagedFresh(true)
    doAssert false
  except ValueError:
    doAssert m.id == 10 and m.name == "orig" and m.data == @[1, 2, 3]

  # Indirect nimcall proc-var
  let pv: proc(cur: ManagedObj, b: bool): ManagedObj {.nimcall.} = makeManaged
  try:
    m = pv(m, true)
    doAssert false
  except ValueError:
    doAssert m.id == 10 and m.name == "orig" and m.data == @[1, 2, 3]

  # Closure
  var salt = 5
  let clo: proc(cur: ManagedObj, b: bool): ManagedObj =
    proc(cur: ManagedObj, b: bool): ManagedObj =
      if b: failWith("clo-managed")
      result = ManagedObj(id: cur.id + salt, name: cur.name, data: cur.data)
  try:
    m = clo(m, true)
    doAssert false
  except ValueError:
    doAssert m.id == 10 and m.name == "orig" and m.data == @[1, 2, 3]

  m = clo(m, false)
  doAssert m.id == 15 and m.name == "orig" and m.data == @[1, 2, 3]
  echo "managed-obj:ok"

# 2. array[4, string] (hidden Result)
proc makeStrArr(a: StrArr, shouldRaise: bool): StrArr {.nimcall.} =
  if shouldRaise: failWith("strarr")
  result = [a[0] & "+", a[1] & "+", a[2] & "+", a[3] & "+"]

proc makeStrArrFresh(shouldRaise: bool): StrArr {.noinline.} =
  if shouldRaise: failWith("strarr-fresh")
  result = ["w", "x", "y", "z"]

proc testArrayStr() =
  var a: StrArr = ["alpha", "beta", "gamma", "delta"]
  try:
    a = makeStrArr(a, true)
    doAssert false
  except ValueError:
    doAssert a == ["alpha", "beta", "gamma", "delta"]

  try:
    a = makeStrArrFresh(true)
    doAssert false
  except ValueError:
    doAssert a == ["alpha", "beta", "gamma", "delta"]

  let pv: proc(a: StrArr, b: bool): StrArr {.nimcall.} = makeStrArr
  try:
    a = pv(a, true)
    doAssert false
  except ValueError:
    doAssert a == ["alpha", "beta", "gamma", "delta"]

  var suffix = "!"
  let clo: proc(a: StrArr, b: bool): StrArr =
    proc(a: StrArr, b: bool): StrArr =
      if b: failWith("clo-strarr")
      result = [a[0] & suffix, a[1], a[2], a[3]]
  try:
    a = clo(a, true)
    doAssert false
  except ValueError:
    doAssert a == ["alpha", "beta", "gamma", "delta"]

  a = clo(a, false)
  doAssert a == ["alpha!", "beta", "gamma", "delta"]
  echo "array-str:ok"

# 3. tuple[a: int, b: seq[int]] (hidden Result)
proc makeTup(t: TupSeq, shouldRaise: bool): TupSeq {.nimcall.} =
  if shouldRaise: failWith("tup")
  result = (t.a + 1, t.b & @[t.a])

proc makeTupFresh(shouldRaise: bool): TupSeq {.noinline.} =
  if shouldRaise: failWith("tup-fresh")
  result = (99, @[99])

proc testTupleSeq() =
  var t: TupSeq = (5, @[10, 20])
  try:
    t = makeTup(t, true)
    doAssert false
  except ValueError:
    doAssert t == (5, @[10, 20])

  try:
    t = makeTupFresh(true)
    doAssert false
  except ValueError:
    doAssert t == (5, @[10, 20])

  let pv: proc(t: TupSeq, b: bool): TupSeq {.nimcall.} = makeTup
  try:
    t = pv(t, true)
    doAssert false
  except ValueError:
    doAssert t == (5, @[10, 20])

  var delta = 2
  let clo: proc(t: TupSeq, b: bool): TupSeq =
    proc(t: TupSeq, b: bool): TupSeq =
      if b: failWith("clo-tup")
      result = (t.a + delta, t.b & @[delta])
  try:
    t = clo(t, true)
    doAssert false
  except ValueError:
    doAssert t == (5, @[10, 20])

  t = clo(t, false)
  doAssert t == (7, @[10, 20, 2])
  echo "tuple-seq:ok"

# 4. Native sum type (`case` / `case of`)
proc describeSum(v: SumVal): string =
  case v
  of SumInt(iv): "i:" & $iv
  of SumStr(sv): "s:" & sv
  of SumSeq(qv): "q:" & $qv

proc makeSum(cur: SumVal, shouldRaise: bool): SumVal {.nimcall.} =
  if shouldRaise: failWith("sum")
  result = SumSeq(qv: @[1, 2, 3])

proc makeSumFresh(shouldRaise: bool): SumVal {.noinline.} =
  if shouldRaise: failWith("sum-fresh")
  result = SumInt(iv: 777)

proc testSumType() =
  var s: SumVal = SumStr(sv: "keep-sum")
  try:
    s = makeSum(s, true)
    doAssert false
  except ValueError:
    doAssert describeSum(s) == "s:keep-sum"

  try:
    s = makeSumFresh(true)
    doAssert false
  except ValueError:
    doAssert describeSum(s) == "s:keep-sum"

  let pv: proc(cur: SumVal, b: bool): SumVal {.nimcall.} = makeSum
  try:
    s = pv(s, true)
    doAssert false
  except ValueError:
    doAssert describeSum(s) == "s:keep-sum"

  var extra = 9
  let clo: proc(cur: SumVal, b: bool): SumVal =
    proc(cur: SumVal, b: bool): SumVal =
      if b: failWith("clo-sum")
      result = SumSeq(qv: @[extra])
  try:
    s = clo(s, true)
    doAssert false
  except ValueError:
    doAssert describeSum(s) == "s:keep-sum"

  s = clo(s, false)
  doAssert describeSum(s) == "q:@[9]"
  echo "sum-type:ok"

# 5. Object and `ref object` inheritance slicing
proc makeBase(shouldRaise: bool): BaseObj {.noinline.} =
  if shouldRaise: failWith("base")
  result = BaseObj(x: 1, tag: "base")

proc makeBaseAliased(b: BaseObj, shouldRaise: bool): BaseObj {.noinline.} =
  if shouldRaise: failWith("base-alias")
  result = BaseObj(x: b.x + 1, tag: b.tag & "+")

proc makeBaseRef(shouldRaise: bool): BaseRef {.noinline.} =
  if shouldRaise: failWith("baseref")
  result = BaseRef(id: 5, label: "new-ref")

proc testInheritanceSlicing() =
  # Value-object slicing through `var BaseObj` parameter (SubObj) must not
  # SIGSEGV reading uninitialized tmp.Sup.m_type when callee raises.
  var sub = SubObj(x: 11, tag: "sub", y: 22, extra: @[3, 4])
  proc assignBase(b: var BaseObj) {.noinline.} =
    b = makeBase(true)
  try:
    assignBase(sub)
    doAssert false
  except ValueError:
    doAssert sub.x == 11 and sub.tag == "sub" and sub.y == 22 and sub.extra == @[3, 4]

  # Aliased BaseObj overwrite through `var BaseObj`
  proc assignBaseAliased(b: var BaseObj) {.noinline.} =
    b = makeBaseAliased(b, true)
  try:
    assignBaseAliased(sub)
    doAssert false
  except ValueError:
    doAssert sub.x == 11 and sub.tag == "sub" and sub.y == 22 and sub.extra == @[3, 4]

  # `ref object` deref slicing (`r[] = makeBase(true)` where `r` is `ref BaseObj` pointing to `ref SubObj`)
  var rsub = new(SubObj)
  rsub.x = 33
  rsub.tag = "rsub"
  rsub.y = 44
  rsub.extra = @[8, 9]
  var rbase: ref BaseObj = rsub
  try:
    rbase[] = makeBase(true)
    doAssert false
  except ValueError:
    doAssert rsub.x == 33 and rsub.tag == "rsub" and rsub.y == 44 and rsub.extra == @[8, 9]

  # `ref object` reference reassignment on raise (must preserve existing ref)
  var br: BaseRef = SubRef(id: 12, label: "subref", detail: @[7])
  try:
    br = makeBaseRef(true)
    doAssert false
  except ValueError:
    doAssert br != nil and br.id == 12 and br.label == "subref"
    doAssert (br of SubRef) and SubRef(br).detail == @[7]

  # Closure returning BaseObj into sliced `var BaseObj`
  var tagPrefix = "clo"
  let cloBase: proc(b: bool): BaseObj =
    proc(b: bool): BaseObj =
      if b: failWith("clo-base")
      result = BaseObj(x: 99, tag: tagPrefix)
  proc assignBaseClo(b: var BaseObj, fn: proc(b: bool): BaseObj) {.noinline.} =
    b = fn(true)
  try:
    assignBaseClo(sub, cloBase)
    doAssert false
  except ValueError:
    doAssert sub.x == 11 and sub.tag == "sub" and sub.y == 22 and sub.extra == @[3, 4]

  echo "ref-obj-slice:ok"

# 6. Indirect proc-var and closure calls returning scalar / string / seq
proc scalarBoom(v: int, shouldRaise: bool): int {.nimcall.} =
  if shouldRaise: failWith("scalar-pv")
  result = v * 2

proc strBoom(s: string, shouldRaise: bool): string {.nimcall.} =
  if shouldRaise: failWith("str-pv")
  result = s & "-ok"

proc testIndirectAndClosure() =
  var n = 42
  let pvInt: proc(v: int, b: bool): int {.nimcall.} = scalarBoom
  try:
    n = pvInt(n, true)
    doAssert false
  except ValueError:
    doAssert n == 42

  var s = "keep-str"
  let pvStr: proc(s: string, b: bool): string {.nimcall.} = strBoom
  try:
    s = pvStr(s, true)
    doAssert false
  except ValueError:
    doAssert s == "keep-str"

  var mult = 3
  let cloInt: proc(v: int, b: bool): int =
    proc(v: int, b: bool): int =
      if b: failWith("clo-int")
      result = v * mult
  try:
    n = cloInt(n, true)
    doAssert false
  except ValueError:
    doAssert n == 42

  var tag = "-clo"
  let cloStr: proc(s: string, b: bool): string =
    proc(s: string, b: bool): string =
      if b: failWith("clo-str")
      result = s & tag
  var finallySaw = ""
  try:
    try:
      s = cloStr(s, true)
      doAssert false
    finally:
      finallySaw = s
  except ValueError:
    doAssert finallySaw == "keep-str" and s == "keep-str"

  n = cloInt(n, false)
  s = cloStr(s, false)
  doAssert n == 126 and s == "keep-str-clo"
  echo "indirect-closure:ok"

# 7. `sink` parameters passed to raising procs (direct, aliased, and closure)
proc consumeStrRaise(x: sink string, shouldRaise: bool): string {.noinline.} =
  if shouldRaise: failWith("sink-str:" & x)
  result = x & "-done"

proc consumeTrackedRaise(t: sink Tracked, shouldRaise: bool): int {.noinline.} =
  if shouldRaise: failWith("sink-tracked:" & t.payload)
  result = t.id

proc consumeManagedRaise(m: sink ManagedObj, shouldRaise: bool): ManagedObj {.noinline.} =
  if shouldRaise: failWith("sink-managed:" & m.name)
  result = ManagedObj(id: m.id + 1, name: m.name & "-ok", data: m.data)

proc testSinkParams() =
  # Live after try: caller must copy into sink so `s` stays intact on raise.
  var s = "alive-sink"
  try:
    s = consumeStrRaise(s, true)
    doAssert false
  except ValueError:
    doAssert s == "alive-sink"

  # Moved tracked value: callee must destroy its sink param exactly once, no double-free.
  trackedDestroys = 0
  block:
    var t = Tracked(id: 1, payload: "moved")
    try:
      discard consumeTrackedRaise(move t, true)
      doAssert false
    except ValueError:
      discard
  doAssert trackedDestroys == 1

  # Used in except: caller copies, callee destroys its copy, caller destroys its copy -> 2.
  trackedDestroys = 0
  block:
    var t = Tracked(id: 2, payload: "copied")
    try:
      discard consumeTrackedRaise(t, true)
      doAssert false
    except ValueError:
      doAssert t.id == 2 and t.payload == "copied"
  doAssert trackedDestroys == 2

  # Hidden-Result + sink aliased overwrite on raise
  var m = ManagedObj(id: 7, name: "sink-obj", data: @[4, 5])
  try:
    m = consumeManagedRaise(m, true)
    doAssert false
  except ValueError:
    doAssert m.id == 7 and m.name == "sink-obj" and m.data == @[4, 5]

  # Closure with sink param
  var prefix = "clo:"
  let cloSink: proc(x: sink string, b: bool): string =
    proc(x: sink string, b: bool): string =
      if b: failWith(prefix & x)
      result = prefix & x
  var cs = "clo-sink-val"
  try:
    cs = cloSink(cs, true)
    doAssert false
  except ValueError:
    doAssert cs == "clo-sink-val"

  echo "sink-params:ok"

# 8. Direct scalar observable store inside try (covers C and C++ --exceptions:goto)
proc boomInt(): int {.noinline.} =
  failWith("boom-int")

proc testScalarObservable() =
  var x = 42
  try:
    x = boomInt()
    doAssert false
  except ValueError:
    doAssert x == 42
  echo "scalar-observable:ok"

testManagedObj()
testArrayStr()
testTupleSeq()
testSumType()
testInheritanceSlicing()
testIndirectAndClosure()
testSinkParams()
testScalarObservable()
