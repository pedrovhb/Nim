discard """
  matrix: "--mm:orc; --mm:arc; --mm:orc -d:nimPreviewNonVarDestructor"
  output: "ok"
"""

import std/tables

var log: seq[string] = @[]
var liveTracked = 0

type
  Tracked = object
    name: string

proc `=copy`(dst: var Tracked, src: Tracked) =
  if dst.name.len > 0:
    log.add "field-destroy:" & dst.name
    dec liveTracked
  dst.name = src.name
  if src.name.len > 0:
    inc liveTracked

proc `=destroy`(x: var Tracked) =
  if x.name.len > 0:
    log.add "field-destroy:" & x.name
    dec liveTracked
    x.name = ""

proc makeTracked(name: string): Tracked =
  inc liveTracked
  Tracked(name: name)

# ---------------------------------------------------------------------------
# 1. Core WebGPU/FFI backend pattern: raw handles + managed Table/seq/string/ref
# ---------------------------------------------------------------------------
type
  SharedNode = ref object
    tag: Tracked

  WgpuBackend = object
    deviceHandle: int
    pipelines: Table[string, int]
    trackedMap: Table[string, Tracked]
    buffers: seq[Tracked]
    label: string
    shared: SharedNode

proc `=copy`(dst: var WgpuBackend, src: WgpuBackend) {.error.}

proc `=preDestroy`(b: var WgpuBackend) =
  if b.deviceHandle != 0:
    # Managed fields MUST still be alive and readable during =preDestroy!
    doAssert b.label.len > 0
    doAssert b.pipelines.len > 0
    doAssert b.shared != nil
    for k, h in b.pipelines:
      log.add "ffi-release-pipe:" & k & ":" & $h
    log.add "ffi-release-dev:" & $b.deviceHandle & ":" & b.label
    b.deviceHandle = 0

proc makeBackend(id: int, label: string): WgpuBackend =
  result = WgpuBackend(
    deviceHandle: id,
    pipelines: {"matmul": id * 10 + 1}.toTable,
    buffers: @[makeTracked("buf-" & label)],
    label: label,
    shared: SharedNode(tag: makeTracked("ref-" & label)),
  )
  result.trackedMap["p0"] = makeTracked("map-" & label)

proc test_coreOrderAndZeroLeaks() =
  log.setLen(0)
  doAssert liveTracked == 0
  block inner:
    var b = makeBackend(7, "gpu0")
    doAssert liveTracked == 3
    doAssert b.pipelines["matmul"] == 71
  # Verify custom FFI cleanup ran BEFORE any managed field teardown!
  doAssert liveTracked == 0
  let idxPipe = log.find("ffi-release-pipe:matmul:71")
  let idxDev = log.find("ffi-release-dev:7:gpu0")
  let idxMap = log.find("field-destroy:map-gpu0")
  let idxBuf = log.find("field-destroy:buf-gpu0")
  let idxRef = log.find("field-destroy:ref-gpu0")
  doAssert idxPipe >= 0 and idxDev > idxPipe
  doAssert idxMap > idxDev
  doAssert idxBuf > idxDev
  doAssert idxRef > idxDev

# ---------------------------------------------------------------------------
# 2. wasMoved / move / sink transfer: NO double-free, NO leaked fields
# ---------------------------------------------------------------------------
proc consumeBackend(b: sink WgpuBackend): int =
  result = b.deviceHandle

proc test_moveAndWasMoved() =
  log.setLen(0)
  doAssert liveTracked == 0
  block sinkTransfer:
    var b = makeBackend(11, "sink1")
    let h = consumeBackend(b)
    doAssert h == 11
  doAssert liveTracked == 0
  # Exactly ONE FFI release for device 11!
  var releases = 0
  for entry in log:
    if entry == "ffi-release-dev:11:sink1": inc releases
  doAssert releases == 1

  log.setLen(0)
  block explicitMove:
    var a = makeBackend(12, "mv1")
    var b = move(a)
    doAssert a.deviceHandle == 0
    doAssert b.deviceHandle == 12
  doAssert liveTracked == 0
  releases = 0
  for entry in log:
    if entry == "ffi-release-dev:12:mv1": inc releases
  doAssert releases == 1

  # Overwrite via =sink releases the old handle & old managed fields cleanly!
  log.setLen(0)
  block sinkOverwrite:
    var a = makeBackend(13, "ov1")
    a = makeBackend(14, "ov2")
    # Old handle 13 must ALREADY be released before scope exit
    doAssert "ffi-release-dev:13:ov1" in log
    doAssert "field-destroy:buf-ov1" in log
    doAssert "ffi-release-dev:14:ov2" notin log
  doAssert liveTracked == 0
  doAssert "ffi-release-dev:14:ov2" in log
  doAssert "field-destroy:buf-ov2" in log

# ---------------------------------------------------------------------------
# 3. Generics with multiple distinct instantiations
# ---------------------------------------------------------------------------
type
  GpuCache[K, V] = object
    handle: int
    entries: Table[K, V]
    keys: seq[K]

proc `=copy`[K, V](dst: var GpuCache[K, V], src: GpuCache[K, V]) {.error.}

proc `=preDestroy`[K, V](c: var GpuCache[K, V]) =
  if c.handle != 0:
    log.add "cache-pre:" & $c.handle & ":len=" & $c.entries.len
    c.handle = 0

proc test_genericsTest() =
  log.setLen(0)
  doAssert liveTracked == 0
  block g1:
    var c1 = GpuCache[string, int](
      handle: 101,
      entries: {"a": 1, "b": 2}.toTable,
      keys: @["a", "b"],
    )
    var c2 = GpuCache[int, Tracked](
      handle: 202,
      keys: @[1],
    )
    c2.entries[1] = makeTracked("gen-val")
    doAssert c1.entries.len == 2
    doAssert c2.entries.len == 1
  doAssert liveTracked == 0
  let iPre1 = log.find("cache-pre:101:len=2")
  let iPre2 = log.find("cache-pre:202:len=1")
  let iField = log.find("field-destroy:gen-val")
  doAssert iPre1 >= 0 and iPre2 >= 0 and iField > iPre2

# ---------------------------------------------------------------------------
# 4. Inheritance: Derived.=preDestroy -> Derived fields -> Base.=preDestroy -> Base fields
# ---------------------------------------------------------------------------
type
  BaseRes {.inheritable.} = object
    baseHandle: int
    baseField: Tracked

  DerivedRes = object of BaseRes
    derivedHandle: int
    derivedField: Tracked

  DerivedNoPre = object of BaseRes
    extraField: Tracked

proc `=preDestroy`(b: var BaseRes) =
  if b.baseHandle != 0:
    log.add "base-pre:" & $b.baseHandle
    b.baseHandle = 0

proc `=preDestroy`(d: var DerivedRes) =
  if d.derivedHandle != 0:
    log.add "derived-pre:" & $d.derivedHandle
    d.derivedHandle = 0

proc test_inheritanceTest() =
  log.setLen(0)
  doAssert liveTracked == 0
  block d1:
    var d = DerivedRes(
      baseHandle: 1, baseField: makeTracked("baseF"),
      derivedHandle: 2, derivedField: makeTracked("derivedF"),
    )
    discard d.baseHandle
  doAssert liveTracked == 0
  doAssert log == @[
    "derived-pre:2",
    "field-destroy:derivedF",
    "base-pre:1",
    "field-destroy:baseF",
  ]

  log.setLen(0)
  block d2:
    var d = DerivedNoPre(
      baseHandle: 3, baseField: makeTracked("baseF2"),
      extraField: makeTracked("extraF2"),
    )
    discard d.baseHandle
  doAssert liveTracked == 0
  doAssert log == @[
    "field-destroy:extraF2",
    "base-pre:3",
    "field-destroy:baseF2",
  ]

# ---------------------------------------------------------------------------
# 5. Nested objects (Outer with =preDestroy, Outer plain, containing Inner with =preDestroy)
# ---------------------------------------------------------------------------
type
  InnerRes = object
    h: int
    f: Tracked

  OuterRes = object
    h: int
    inner: InnerRes
    f: Tracked

  OuterPlain = object
    inner: InnerRes
    f: Tracked

proc `=preDestroy`(x: var InnerRes) =
  if x.h != 0:
    log.add "inner-pre:" & $x.h
    x.h = 0

proc `=preDestroy`(x: var OuterRes) =
  if x.h != 0:
    # Inner is STILL alive during Outer.=preDestroy!
    doAssert x.inner.h != 0
    log.add "outer-pre:" & $x.h
    x.h = 0

proc test_nestedTest() =
  log.setLen(0)
  doAssert liveTracked == 0
  block n1:
    var o = OuterRes(
      h: 10,
      inner: InnerRes(h: 20, f: makeTracked("inF")),
      f: makeTracked("outF"),
    )
    discard o.h
  doAssert liveTracked == 0
  doAssert log[0] == "outer-pre:10"
  let iInPre = log.find("inner-pre:20")
  let iInF = log.find("field-destroy:inF")
  let iOutF = log.find("field-destroy:outF")
  doAssert iInPre > 0 and iInF > iInPre and iOutF > 0

  log.setLen(0)
  block n2:
    var o = OuterPlain(
      inner: InnerRes(h: 30, f: makeTracked("inF2")),
      f: makeTracked("outF2"),
    )
    discard o.inner.h
  doAssert liveTracked == 0
  doAssert log.find("inner-pre:30") >= 0
  doAssert log.find("field-destroy:inF2") > log.find("inner-pre:30")
  doAssert log.find("field-destroy:outF2") >= 0

# ---------------------------------------------------------------------------
# 6. ref object + non-var =preDestroy signature
# ---------------------------------------------------------------------------
type
  RefResObj = object
    h: int
    items: seq[Tracked]
  RefRes = ref RefResObj

proc `=preDestroy`(x: var RefResObj) =
  if x.h != 0:
    log.add "refobj-pre:" & $x.h
    x.h = 0

type
  ValPreObj = object
    h: int
    f: Tracked

proc `=preDestroy`(x: ValPreObj) =
  if x.h != 0:
    log.add "valpre:" & $x.h

proc test_refAndValParamTest() =
  log.setLen(0)
  doAssert liveTracked == 0
  block r1:
    var r = RefRes(h: 77, items: @[makeTracked("refItem")])
    doAssert r.h == 77
  doAssert liveTracked == 0
  doAssert log == @["refobj-pre:77", "field-destroy:refItem"]

  log.setLen(0)
  block v1:
    var v = ValPreObj(h: 88, f: makeTracked("valF"))
    discard v.h
  doAssert liveTracked == 0
  doAssert log == @["valpre:88", "field-destroy:valF"]

# ---------------------------------------------------------------------------
# 7. Stress loop for zero managed leaks
# ---------------------------------------------------------------------------
proc test_leakStress() =
  log.setLen(0)
  for i in 1..200:
    var b = makeBackend(i, "iter" & $i)
    doAssert b.deviceHandle == i
  doAssert liveTracked == 0

# ---------------------------------------------------------------------------
# 8. Negative compile-time checks: mutual exclusion with =destroy & bad signature
# ---------------------------------------------------------------------------
static:
  doAssert compiles(block:
    type ValidPre = object
      x: int
    proc `=preDestroy`(a: var ValidPre) = discard
  )
  doAssert not compiles(block:
    type Conflict1 = object
      x: int
    proc `=destroy`(a: var Conflict1) = discard
    proc `=preDestroy`(a: var Conflict1) = discard
  )
  doAssert not compiles(block:
    type Conflict2 = object
      x: int
    proc `=preDestroy`(a: var Conflict2) = discard
    proc `=destroy`(a: var Conflict2) = discard
  )
  doAssert not compiles(block:
    type BadSig = object
      x: int
    proc `=preDestroy`(a: var BadSig, extra: int) = discard
  )

test_coreOrderAndZeroLeaks()
test_moveAndWasMoved()
test_genericsTest()
test_inheritanceTest()
test_nestedTest()
test_refAndValParamTest()
test_leakStress()

echo "ok"
