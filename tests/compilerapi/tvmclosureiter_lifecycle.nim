discard """
  output: "VM closure iterator lifecycle and heap reclamation passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import ../../compiler/[ast, commands, condsyms, idents, modulegraphs,
  modules, nimeval, nimrepl, options, parser, pathutils, pipelines, sem, vm,
  vmdef, vmmem]
import std/[importutils, os, strutils, tables]

privateAccess(Interpreter)
privateAccess(ReplSession)

# =============================================================================
# 1. Native runtime + CTFE closure-iterator exception escape semantics
# =============================================================================
type
  CustomIterError = object of CatchableError
  FinallyIterError = object of CatchableError

proc checkNativeClosureIterLifecycle(): bool =
  # 1a. try/finally around yield (ctx.hasExceptions == true):
  #     normal completion, caught exception, unhandled escape after yield,
  #     unhandled escape before first yield, nested try/finally, exception in finally.
  block tryFinallyNormalAndCaught:
    var finallyCount = 0
    proc makeIter(mode: int): (iterator(): int {.closure.}) =
      result = iterator(): int {.closure.} =
        try:
          try:
            if mode == 3:
              raise newException(CustomIterError, "escape-before-yield")
            yield 10
            if mode == 1:
              raise newException(CustomIterError, "caught-mid")
            elif mode == 2:
              raise newException(CustomIterError, "escape-after-yield")
            yield 20
          except CustomIterError as e:
            if mode == 1:
              yield 99
            else:
              raise e
        finally:
          inc finallyCount

    # Normal completion
    let it0 = makeIter(0)
    doAssert it0() == 10 and not finished(it0)
    doAssert it0() == 20 and not finished(it0)
    discard it0()
    doAssert finished(it0)
    doAssert finallyCount == 1
    doAssert it0() == 0 and finished(it0) and finallyCount == 1

    # Caught exception inside iterator
    let it1 = makeIter(1)
    doAssert it1() == 10 and not finished(it1)
    doAssert it1() == 99 and not finished(it1)
    discard it1()
    doAssert finished(it1)
    doAssert finallyCount == 2
    doAssert it1() == 0 and finished(it1) and finallyCount == 2

    # Unhandled escape after yield
    let it2 = makeIter(2)
    doAssert it2() == 10 and not finished(it2)
    var caughtMsg = ""
    try:
      discard it2()
    except CustomIterError as e:
      caughtMsg = e.msg
    doAssert caughtMsg == "escape-after-yield"
    doAssert finished(it2), "finished(it2) must be true after unhandled escape"
    doAssert finallyCount == 3, "finally must run once on unhandled escape"
    # Calling finished iterator after escape must be a safe no-op
    doAssert it2() == 0 and finished(it2) and finallyCount == 3

    # Unhandled escape before first yield
    let it3 = makeIter(3)
    caughtMsg = ""
    try:
      discard it3()
    except CustomIterError as e:
      caughtMsg = e.msg
    doAssert caughtMsg == "escape-before-yield"
    doAssert finished(it3), "finished(it3) must be true after escape before first yield"
    doAssert finallyCount == 4
    doAssert it3() == 0 and finished(it3) and finallyCount == 4

  block nestedTryFinallyAndFinallyThrow:
    var order: seq[string] = @[]
    let itNested = iterator(): int {.closure.} =
      try:
        try:
          yield 1
          raise newException(CustomIterError, "nested-boom")
        finally:
          order.add "inner"
      finally:
        order.add "outer"

    doAssert itNested() == 1
    var msg = ""
    try:
      discard itNested()
    except CustomIterError as e:
      msg = e.msg
    doAssert msg == "nested-boom"
    doAssert order == @["inner", "outer"]
    doAssert finished(itNested)
    doAssert itNested() == 0 and order == @["inner", "outer"]

    var finRuns = 0
    let itFinThrow = iterator(): int {.closure.} =
      try:
        yield 7
        raise newException(CustomIterError, "original")
      finally:
        inc finRuns
        raise newException(FinallyIterError, "from-finally")

    doAssert itFinThrow() == 7
    msg = ""
    try:
      discard itFinThrow()
    except FinallyIterError as e:
      msg = e.msg
    doAssert msg == "from-finally"
    doAssert finRuns == 1
    doAssert finished(itFinThrow)
    doAssert itFinThrow() == 0 and finRuns == 1

  # 1b. Iterators WITHOUT yield inside try (ctx.hasExceptions == false):
  #     no try at all (after/before yield), try/finally without yield, raises:[].
  block noYieldInTryEscapes:
    var sideEffects = 0
    let itNoTryAfter = iterator(): int {.closure.} =
      inc sideEffects
      yield 42
      inc sideEffects
      raise newException(CustomIterError, "plain-after")

    doAssert itNoTryAfter() == 42 and not finished(itNoTryAfter)
    var msg = ""
    try:
      discard itNoTryAfter()
    except CustomIterError as e:
      msg = e.msg
    doAssert msg == "plain-after"
    doAssert finished(itNoTryAfter), "non-try iterator must be finished after escape"
    doAssert sideEffects == 2
    doAssert itNoTryAfter() == 0 and finished(itNoTryAfter) and sideEffects == 2

    var preRuns = 0
    let itNoTryBefore = iterator(): int {.closure.} =
      inc preRuns
      if preRuns > 0:
        raise newException(CustomIterError, "plain-before")
      yield 1

    msg = ""
    try:
      discard itNoTryBefore()
    except CustomIterError as e:
      msg = e.msg
    doAssert msg == "plain-before"
    doAssert finished(itNoTryBefore)
    doAssert preRuns == 1
    doAssert itNoTryBefore() == 0 and finished(itNoTryBefore) and preRuns == 1

    var localFinally = 0
    let itLocalTryFinally = iterator(): int {.closure.} =
      yield 5
      try:
        raise newException(CustomIterError, "local-try-escape")
      finally:
        inc localFinally

    doAssert itLocalTryFinally() == 5
    msg = ""
    try:
      discard itLocalTryFinally()
    except CustomIterError as e:
      msg = e.msg
    doAssert msg == "local-try-escape"
    doAssert localFinally == 1
    doAssert finished(itLocalTryFinally)
    doAssert itLocalTryFinally() == 0 and localFinally == 1

    # Verify {.raises: [].} closure iterators still compile and work cleanly
    let itNoRaise = iterator(): int {.closure, raises: [].} =
      yield 100
      yield 200
    doAssert itNoRaise() == 100 and not finished(itNoRaise)
    doAssert itNoRaise() == 200 and not finished(itNoRaise)
    discard itNoRaise()
    doAssert finished(itNoRaise)

  result = true

const ctfeOk = checkNativeClosureIterLifecycle()
static:
  doAssert ctfeOk
doAssert checkNativeClosureIterLifecycle()

# =============================================================================
# 2. VM (nimeval + ORC VM) closure-iterator lifecycle, exception escape, & GC
# =============================================================================
let stdlib = findNimStdLibCompileTime()
let searchPaths = [stdlib, stdlib / "pure", stdlib / "core"]

proc testVmLifecycleAndReclamation(useOrc: bool) =
  var interp: Interpreter = nil
  var graph: ModuleGraph
  var mainModule: PSym
  var idgen: IdGenerator
  var ctx: PCtx

  if not useOrc:
    interp = createInterpreter(
      "vm_closureiter_lifecycle.nim",
      searchPaths,
      defines = @[("noSignalHandler", "true")]
    )
    graph = interp.graph
    mainModule = interp.mainModule
    idgen = interp.idgen
    ctx = PCtx(graph.vm)
  else:
    var conf = newConfigRef()
    initOrcDefines(conf)
    var cache = newIdentCache()
    graph = newModuleGraph(cache, conf)
    connectPipelineCallbacks(graph)
    initDefines(conf.symbols)
    defineSymbol(conf.symbols, "noSignalHandler", "true")
    initOrcDefines(conf)
    for p in searchPaths:
      conf.searchPaths.add(AbsoluteDir p)
      if conf.libpath.isEmpty: conf.libpath = AbsoluteDir p
    mainModule = graph.makeModule("vm_closureiter_lifecycle_orc.nim")
    incl(mainModule, sfMainModule)
    idgen = idGeneratorFromModule(mainModule)
    ctx = newCtx(mainModule, cache, graph, idgen)
    ctx.mode = emRepl
    ctx.registerAdditionalOps()
    graph.vm = ctx
    setPipeLinePass(graph, EvalPass)
    graph.compilePipelineSystemModule()

  defer:
    if interp != nil:
      interp.destroyInterpreter()
    else:
      disposeMemory(ctx.mem)

  doAssert (optSeqDestructors in graph.config.globalOptions) == useOrc
  let semantic = preparePContext(graph, mainModule, idgen)
  let scriptName = if useOrc: "vm_closureiter_lifecycle_orc.nim" else: "vm_closureiter_lifecycle.nim"

  proc evalStmtChunk(code: string) =
    let parsed = parseString(code, graph.cache, graph.config, scriptName)
    prePass(semantic, parsed)
    let checked = semWithPContext(semantic, parsed)
    setupGlobalCtx(mainModule, graph, idgen)
    discard interpreterCode(ctx, checked)

  proc evalExprChunk(exprSrc: string): PNode =
    let parsed = parseString(exprSrc, graph.cache, graph.config, scriptName)
    let checked = semExprWithPContext(semantic, parsed[0])
    setupGlobalCtx(mainModule, graph, idgen)
    result = evalExpr(ctx, checked)

  evalStmtChunk("""
type
  CancelErr* = object of CatchableError
  StepIter* = iterator(): string {.closure.}
  CycleNode* = ref object
    tag*: string
    next*: CycleNode

var gFinallyCount* = 0
var gTask*: StepIter = nil
var gLiveTasks*: seq[StepIter] = @[]

proc makeTryIter*(label: string; mode: int): StepIter =
  result = iterator(): string {.closure.} =
    var acc = "init:" & label
    try:
      try:
        if mode == 3:
          raise newException(CancelErr, "pre-yield:" & label)
        yield acc & ":s1"
        acc.add "|after1"
        if mode == 1:
          raise newException(CancelErr, "caught:" & label)
        elif mode == 2:
          raise newException(CancelErr, "escape:" & label)
        yield acc & ":s2"
        acc.add "|after2"
      except CancelErr as e:
        if mode == 1:
          yield "handled:" & e.msg
        else:
          raise e
    finally:
      inc gFinallyCount

proc makePlainIter*(label: string; failAfterYield: bool): StepIter =
  result = iterator(): string {.closure.} =
    var buf = "plain:" & label
    if not failAfterYield:
      raise newException(CancelErr, "plain-pre:" & label)
    yield buf
    raise newException(CancelErr, "plain-post:" & label)

proc runLifecycleChecks*(): bool =
  # 1. Try/finally normal
  gFinallyCount = 0
  var it = makeTryIter("norm", 0)
  doAssert it() == "init:norm:s1" and not finished(it)
  doAssert it() == "init:norm|after1:s2" and not finished(it)
  discard it()
  doAssert finished(it) and gFinallyCount == 1
  doAssert it() == "" and finished(it) and gFinallyCount == 1

  # 2. Try/finally caught cancel
  it = makeTryIter("caught", 1)
  doAssert it() == "init:caught:s1"
  doAssert it() == "handled:caught:caught"
  discard it()
  doAssert finished(it) and gFinallyCount == 2
  doAssert it() == "" and finished(it) and gFinallyCount == 2

  # 3. Try/finally uncaught escape after yield -> finished(it) == true
  it = makeTryIter("esc", 2)
  doAssert it() == "init:esc:s1"
  var err = ""
  try:
    discard it()
  except CancelErr as e:
    err = e.msg
  doAssert err == "escape:esc"
  doAssert finished(it)
  doAssert gFinallyCount == 3
  doAssert it() == "" and finished(it) and gFinallyCount == 3

  # 4. Try/finally uncaught escape before first yield
  it = makeTryIter("pre", 3)
  err = ""
  try:
    discard it()
  except CancelErr as e:
    err = e.msg
  doAssert err == "pre-yield:pre"
  doAssert finished(it)
  doAssert gFinallyCount == 4
  doAssert it() == "" and finished(it) and gFinallyCount == 4

  # 5. Non-try iterator escape after yield & before yield
  var p1 = makePlainIter("p1", true)
  doAssert p1() == "plain:p1"
  err = ""
  try:
    discard p1()
  except CancelErr as e:
    err = e.msg
  doAssert err == "plain-post:p1"
  doAssert finished(p1)
  doAssert p1() == "" and finished(p1)

  var p2 = makePlainIter("p2", false)
  err = ""
  try:
    discard p2()
  except CancelErr as e:
    err = e.msg
  doAssert err == "plain-pre:p2"
  doAssert finished(p2)
  doAssert p2() == "" and finished(p2)
  result = true

proc startTask*(label: string; mode: int) =
  gTask = makeTryIter(label, mode)

proc stepTask*(): string =
  if gTask.isNil or finished(gTask): return "DONE"
  try:
    let v = gTask()
    if finished(gTask): "DONE" else: v
  except CancelErr as e:
    doAssert finished(gTask), "raw finished(gTask) must be true on uncaught escape"
    gTask = nil
    "ESC:" & e.msg

proc clearTask*() =
  gTask = nil

proc runOneCycle*(label: string; mode: int): string =
  startTask(label, mode)
  var last = ""
  while true:
    let s = stepTask()
    if s == "DONE" or (s.len >= 4 and s[0..3] == "ESC:"):
      last = s
      break
    last = s
  clearTask()
  result = last

proc allocCycleGarbage*(tag: string): int =
  let a = CycleNode(tag: "A:" & tag)
  let b = CycleNode(tag: "B:" & tag, next: a)
  a.next = b
  result = a.tag.len + b.tag.len

proc spawnConcurrentTasks*() =
  gLiveTasks = @[
    makeTryIter("live0", 0),
    makeTryIter("live1", 0),
    makeTryIter("live2", 0),
  ]

proc stepConcurrent*(idx: int): string =
  let v = gLiveTasks[idx]()
  if finished(gLiveTasks[idx]): "DONE" else: v

proc shrinkConcurrent*() =
  gLiveTasks.setLen(0)

proc clearConcurrent*() =
  gLiveTasks = @[]

proc loopManyIters*(n: int): int =
  for i in 0 ..< n:
    let it = makeTryIter("loop-" & $i, i mod 3)
    try:
      while not finished(it):
        let v = it()
        result += v.len
    except CancelErr:
      doAssert finished(it)
""")

  doAssert evalExprChunk("runLifecycleChecks()").intVal != 0

  # Warmup once so lazy codegen / globals settle
  discard evalExprChunk("""runOneCycle("warm0", 0)""")
  discard evalExprChunk("""runOneCycle("warm1", 1)""")
  discard evalExprChunk("""runOneCycle("warm2", 2)""")
  if not useOrc:
    discard evalExprChunk("""allocCycleGarbage("warm")""")

  let stackBefore = ctx.mem.stackMark()
  let globalsBefore = ctx.globalAddrs.len
  let heapBefore16 = ctx.mem.bytesInUse

  # Steady-state 16 cycles across normal, caught, and uncaught-escape modes
  for i in 0 ..< 16:
    let mode = i mod 3
    let r = evalExprChunk("runOneCycle(\"c16_" & $i & "\", " & $mode & ")").strVal
    if mode == 2:
      doAssert r == "ESC:escape:c16_" & $i
    else:
      doAssert r == "DONE"
    doAssert ctx.mem.stackMark() == stackBefore
    doAssert ctx.globalAddrs.len == globalsBefore
  let heapAfter16 = ctx.mem.bytesInUse
  doAssert heapAfter16 - heapBefore16 == 0,
    "expected 0 B delta over 16 cycles (useOrc=" & $useOrc & "), got " &
    $(heapAfter16 - heapBefore16)

  # Steady-state 64 cycles (proves 0 linear growth)
  let heapBefore64 = ctx.mem.bytesInUse
  for i in 0 ..< 64:
    let mode = i mod 3
    let r = evalExprChunk("runOneCycle(\"c64_" & $i & "\", " & $mode & ")").strVal
    if mode == 2:
      doAssert r == "ESC:escape:c64_" & $i
    else:
      doAssert r == "DONE"
    doAssert ctx.mem.stackMark() == stackBefore
    doAssert ctx.globalAddrs.len == globalsBefore
  let heapAfter64 = ctx.mem.bytesInUse
  doAssert heapAfter64 - heapBefore64 == 0,
    "expected 0 B delta over 64 cycles (useOrc=" & $useOrc & "), got " &
    $(heapAfter64 - heapBefore64)

  # Cyclic ref garbage reclamation under default (mark-and-sweep) VM mode
  if not useOrc:
    let heapBeforeCycle = ctx.mem.bytesInUse
    for i in 0 ..< 32:
      doAssert evalExprChunk("allocCycleGarbage(\"g" & $i & "\")").intVal > 0
    doAssert ctx.mem.bytesInUse == heapBeforeCycle,
      "cyclic refs leaked: " & $(ctx.mem.bytesInUse - heapBeforeCycle)

  # Live concurrent closure iterators in seq[StepIter] must survive intervening GC sweeps
  let heapBeforeLive = ctx.mem.bytesInUse
  discard evalExprChunk("spawnConcurrentTasks()")
  doAssert ctx.mem.bytesInUse > heapBeforeLive
  doAssert evalExprChunk("stepConcurrent(0)").strVal == "init:live0:s1"
  # Interleave garbage cycles to trigger GC sweeps while tasks 0..2 are suspended
  for i in 0 ..< 10:
    discard evalExprChunk("runOneCycle(\"inter_" & $i & "\", " & $(i mod 3) & ")")
  doAssert evalExprChunk("stepConcurrent(1)").strVal == "init:live1:s1"
  doAssert evalExprChunk("stepConcurrent(2)").strVal == "init:live2:s1"
  doAssert evalExprChunk("stepConcurrent(0)").strVal == "init:live0|after1:s2"
  doAssert evalExprChunk("stepConcurrent(1)").strVal == "init:live1|after1:s2"
  doAssert evalExprChunk("stepConcurrent(2)").strVal == "init:live2|after1:s2"
  doAssert evalExprChunk("stepConcurrent(0)").strVal == "DONE"
  doAssert evalExprChunk("stepConcurrent(1)").strVal == "DONE"
  doAssert evalExprChunk("stepConcurrent(2)").strVal == "DONE"
  let heapWhileLive = ctx.mem.bytesInUse
  discard evalExprChunk("shrinkConcurrent()")
  # Shrinking via setLen(0) must release all 3 closure environments (leaving at most the empty seq buffer)
  doAssert ctx.mem.bytesInUse < heapWhileLive,
    "shrinkConcurrent() did not release closure envs (useOrc=" & $useOrc & ")"
  doAssert ctx.mem.bytesInUse - heapBeforeLive <= 128,
    "shrinkConcurrent() pinned dead closure envs (useOrc=" & $useOrc & "): " &
    $(ctx.mem.bytesInUse - heapBeforeLive)
  discard evalExprChunk("clearConcurrent()")
  doAssert ctx.mem.bytesInUse == heapBeforeLive,
    "concurrent seq[StepIter] leaked (useOrc=" & $useOrc & "): " &
    $(ctx.mem.bytesInUse - heapBeforeLive)

  # Mid-execution GC under a tight maxBytesInUse ceiling during a 500-iteration VM loop
  let heapBeforeLimit = ctx.mem.bytesInUse
  ctx.mem.maxBytesInUse = heapBeforeLimit + 64 * 1024
  let totalChars = evalExprChunk("loopManyIters(500)").intVal
  doAssert totalChars > 0
  doAssert ctx.mem.bytesInUse == heapBeforeLimit,
    "loopManyIters leaked (useOrc=" & $useOrc & "): " &
    $(ctx.mem.bytesInUse - heapBeforeLimit)
  ctx.mem.maxBytesInUse = 0

testVmLifecycleAndReclamation(useOrc = false)
testVmLifecycleAndReclamation(useOrc = true)

# =============================================================================
# 3. VM (nimrepl) interactive session lifecycle & heap reclamation
# =============================================================================
block testNimReplLifecycle:
  let s = createReplSession(
    scriptName = "repl_closure_lifecycle.nim",
    searchPaths = searchPaths,
    defines = @[("noSignalHandler", "true")]
  )
  defer: s.destroyReplSession()

  let ctx = PCtx(s.interp.graph.vm)
  var r = s.evalChunk("""
type ReplCancel = object of CatchableError
type ReplIter = iterator(): string {.closure.}
var rFinally = 0
var rTask: ReplIter = nil

proc makeReplTask(tag: string; fail: bool): ReplIter =
  result = iterator(): string {.closure.} =
    var msg = "repl:" & tag
    try:
      yield msg & ":step1"
      if fail:
        raise newException(ReplCancel, "repl-fail:" & tag)
      yield msg & ":step2"
    finally:
      inc rFinally
""")
  doAssert r.status == tsOk, $r.diagnostics

  # Warmup one cycle
  r = s.evalChunk("""
rTask = makeReplTask("warm", false)
doAssert rTask() == "repl:warm:step1"
doAssert rTask() == "repl:warm:step2"
discard rTask()
doAssert finished(rTask)
rTask = nil
""")
  doAssert r.status == tsOk, $r.diagnostics

  r = s.evalChunk("""
proc runReplEscapeCycle(idx: int) =
  let tag = "esc" & $idx
  rTask = makeReplTask(tag, true)
  doAssert rTask() == "repl:" & tag & ":step1"
  var got = ""
  try:
    discard rTask()
  except ReplCancel as e:
    got = e.msg
  doAssert got == "repl-fail:" & tag
  doAssert finished(rTask)
  doAssert rTask() == ""
  doAssert finished(rTask)
  rTask = nil
""")
  doAssert r.status == tsOk, $r.diagnostics

  # Warmup escape cycle so lazy codegen settles
  r = s.evalChunk("runReplEscapeCycle(0)")
  doAssert r.status == tsOk, $r.diagnostics

  let heapBaseline = ctx.mem.bytesInUse
  for i in 1 .. 16:
    r = s.evalChunk("runReplEscapeCycle(" & $i & ")")
    doAssert r.status == tsOk, $r.diagnostics

  doAssert ctx.mem.bytesInUse == heapBaseline,
    "nimrepl leaked across 16 escape cycles: " & $(ctx.mem.bytesInUse - heapBaseline)

  r = s.evalChunk("rFinally")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 18

echo "VM closure iterator lifecycle and heap reclamation passed"
