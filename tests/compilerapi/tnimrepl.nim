discard """
  output: "nimrepl passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import ../../compiler/[ast, lineinfos, msgs, nimeval, nimrepl, options, pathutils, sempass2, vm, vmdef, vmmem]
import std/[os, strutils, tables]

let stdlib = findNimStdLibCompileTime()
let searchPaths = [stdlib, stdlib / "pure", stdlib / "core"]

proc newTestSession(name = "repl_session.nim",
                    policy: EffectPolicy = nil): ReplSession =
  createReplSession(
    scriptName = name,
    searchPaths = searchPaths,
    defines = @[("noSignalHandler", "true")],
    effectPolicy = policy
  )

# =============================================================================
# 1. Multi-turn state: var, let, const, type, proc, template, macro, import
# =============================================================================
block multiTurnState:
  let s = newTestSession("multi_turn.nim")
  defer: s.destroyReplSession()

  var r = s.evalChunk("""
import std/strutils
var counter = 10
let base = 5
const factor = 2
type Pair = object
  a: int
  b: string
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert not r.hasValue

  r = s.evalChunk("""
proc bump(delta: int): int =
  counter += delta
  counter * factor + base

template twice(body: untyped): untyped =
  body
  body
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert not r.hasValue

  r = s.evalChunk("""
import std/macros
macro makeAdder(name: untyped; amount: static int): untyped =
  quote do:
    proc `name`(v: int): int = v + `amount`
makeAdder(addSeven, 7)
""")
  doAssert r.status == tsOk, $r.diagnostics

  r = s.evalChunk("""
twice:
  inc counter
Pair(a: bump(3) + addSeven(1), b: "ok".toUpperAscii)
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue
  doAssert r.valueTypeStr == "Pair"
  let formatted = formatValueBudgeted(r.valueNode, r.valueType)
  # counter: 10 -> +2 (twice inc) = 12 -> +3 (bump) = 15; bump = 15*2+5 = 35; addSeven(1) = 8; total = 43
  doAssert formatted == """Pair(a: 43, b: "OK")""", "got: " & formatted

# =============================================================================
# 2. Multi-statement chunk with trailing auto-captured expression
#    (overloads, generics, if-expr, void call, explicit discard, empty chunk)
# =============================================================================
block trailingExpressions:
  let s = newTestSession("trailing_expr.nim")
  defer: s.destroyReplSession()

  var r = s.evalChunk("""
var acc = 1
proc combine(x: int): int = acc + x
proc combine(x: string): string = x & ":" & $acc
proc id[T](x: T): T = x
proc bumpVoid() = inc acc
""")
  doAssert r.status == tsOk, $r.diagnostics

  # Multi-statement with overloaded + generic trailing expression
  r = s.evalChunk("""
inc acc
id(combine(40))
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue
  doAssert r.valueNode.intVal == 42
  doAssert r.valueTypeStr == "int"

  r = s.evalChunk("""combine("val")""")
  doAssert r.status == tsOk
  doAssert r.hasValue
  doAssert r.valueNode.strVal == "val:2"
  doAssert r.valueTypeStr == "string"

  # if-expression as trailing value
  r = s.evalChunk("""
let flag = acc == 2
if flag: "yes" else: "no"
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue
  doAssert r.valueNode.strVal == "yes"

  # if-statement without else (void statement, not value)
  r = s.evalChunk("""
if acc == 2:
  inc acc
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert not r.hasValue

  # void call as trailing expression
  r = s.evalChunk("bumpVoid()")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert not r.hasValue

  r = s.evalChunk("acc")
  doAssert r.status == tsOk
  doAssert r.hasValue and r.valueNode.intVal == 4

  # explicit discard produces no value
  r = s.evalChunk("discard combine(100)")
  doAssert r.status == tsOk
  doAssert not r.hasValue

  # comments-only / empty chunk
  r = s.evalChunk("# just a comment\n")
  doAssert r.status == tsOk
  doAssert not r.hasValue

# =============================================================================
# 3. Top-level shadowing (variables + closures + self-ref + proc redefinition)
# =============================================================================
block topLevelShadowing:
  let s = newTestSession("shadowing.nim")
  defer: s.destroyReplSession()

  var r = s.evalChunk("""
let x = 10
proc getOld(): int = x
proc compute(a: int): int = a + 1
proc compute(a: string): string = a & "!"
proc callOldCompute(): int = compute(5)
""")
  doAssert r.status == tsOk, $r.diagnostics

  # Shadow `x` with a completely different type
  r = s.evalChunk("""let x = "hello"""")
  doAssert r.status == tsOk, $r.diagnostics

  r = s.evalChunk("x")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.strVal == "hello"

  # Old proc still closes over the original `x` global (10)
  r = s.evalChunk("getOld()")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 10

  # Self-referencing shadow (`let y = 3` -> `let y = y * 4`)
  r = s.evalChunk("let y = 3")
  doAssert r.status == tsOk
  r = s.evalChunk("let y = y * 4\ny")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 12

  # Redefining `proc compute(a: int): int` in a later turn AND calling it in same turn
  r = s.evalChunk("""
proc compute(a: int): int = a * 10
compute(5)
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 50

  # Subsequent turn still resolves to new `compute(int)`, keeps `compute(string)`,
  # and `callOldCompute()` still invokes the original `compute(int)`.
  r = s.evalChunk("compute(7)")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 70

  r = s.evalChunk("""compute("hi")""")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.strVal == "hi!"

  r = s.evalChunk("callOldCompute()")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 6

  # Within-turn duplicate definition must still be a compile error!
  r = s.evalChunk("""
let dup = 1
let dup = 2
""")
  doAssert r.status == tsCompileError

# =============================================================================
# 4. Atomic compile-error rollback (no side effects executed, no leaked symbols)
# =============================================================================
block compileErrorRollback:
  let s = newTestSession("rollback.nim")
  defer: s.destroyReplSession()

  var r = s.evalChunk("var hits = 0")
  doAssert r.status == tsOk

  # Chunk with side effect + new var + import before a semantic error
  r = s.evalChunk("""
import std/sequtils
inc hits
var leaked = 99
doesNotExist()
""")
  doAssert r.status == tsCompileError
  doAssert r.diagnostics.len > 0
  var sawError = false
  for d in r.diagnostics:
    if d.severity == Severity.Error:
      sawError = true
  doAssert sawError

  # Side effect did NOT execute
  r = s.evalChunk("hits")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 0

  # `leaked` is NOT visible in the next turn
  r = s.evalChunk("leaked")
  doAssert r.status == tsCompileError

  # `doesNotExist` did not leave a stale error symbol in moduleScope; defining it works!
  r = s.evalChunk("""
proc doesNotExist(): int = 123
doesNotExist()
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 123

  # Syntax error also rolls back cleanly without corrupting the session
  r = s.evalChunk("let broken = [1, 2,")
  doAssert r.status == tsCompileError
  r = s.evalChunk("hits + 5")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 5

# =============================================================================
# 5. Static effect gating via `trackStmtEffects` (direct + transitive + rollback)
# =============================================================================
block staticEffectGating:
  var readCalls = 0
  var writeCalls = 0

  let s = newTestSession("effect_gate.nim")
  defer: s.destroyReplSession()

  let mainMod = s.interp.getMainModule()
  let pkgName = mainMod.owner.name.s
  let modName = mainMod.name.s

  s.implementRoutine(pkgName, modName, "readFs", proc (a: VmArgs) {.gcsafe.} =
    {.cast(gcsafe).}:
      inc readCalls
      let path = getString(a, 0)
      setResult(a, "contents:" & path)
  )
  s.implementRoutine(pkgName, modName, "writeFs", proc (a: VmArgs) {.gcsafe.} =
    {.cast(gcsafe).}:
      inc writeCalls
  )

  # Define effect types, tagged host callbacks, and transitive helper procs.
  # Defining procs must NOT trigger WriteFsEffect because they are not called yet.
  var r = s.evalChunk("""
type
  ReadFsEffect = object of RootEffect
  WriteFsEffect = object of RootEffect

proc readFs(path: string): string {.tags: [ReadFsEffect].} =
  discard

proc writeFs(path, data: string) {.tags: [WriteFsEffect].} =
  discard

proc helperRead(p: string): string =
  readFs(p)

proc deepWrite(p, d: string) =
  writeFs(p, d)

proc helperWrite(p: string) =
  let cur = helperRead(p)
  deepWrite(p, cur & "!")
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.effects.tags.len == 0, "proc definitions should have no runtime tags: " & $r.effects.tags

  # Install read-only policy: block any turn whose inferred tags include WriteFsEffect.
  s.setEffectPolicy(proc (effects: TurnEffects; checkedAst: PNode): bool {.gcsafe.} =
    "WriteFsEffect" notin effects.tags
  )

  # Direct read passes and infers ReadFsEffect
  r = s.evalChunk("""readFs("/tmp/a.txt")""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.strVal == "contents:/tmp/a.txt"
  doAssert "ReadFsEffect" in r.effects.tags
  doAssert "WriteFsEffect" notin r.effects.tags
  doAssert readCalls == 1
  doAssert writeCalls == 0

  # Transitive read through helper proc passes and infers ReadFsEffect
  r = s.evalChunk("""helperRead("/tmp/b.txt")""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.strVal == "contents:/tmp/b.txt"
  doAssert "ReadFsEffect" in r.effects.tags
  doAssert readCalls == 2
  doAssert writeCalls == 0

  # Direct write is blocked BEFORE execution; prior side effect and var do NOT leak
  r = s.evalChunk("""
var blockedVar = 777
discard readFs("/tmp/should_not_run.txt")
writeFs("/tmp/out.txt", "boom")
""")
  doAssert r.status == tsPolicyBlocked
  doAssert "WriteFsEffect" in r.effects.tags
  doAssert "ReadFsEffect" in r.effects.tags
  doAssert readCalls == 2, "readFs before blocked writeFs must not have executed"
  doAssert writeCalls == 0, "blocked writeFs must not have executed"

  # Verify blockedVar was rolled back
  r = s.evalChunk("blockedVar")
  doAssert r.status == tsCompileError

  # Transitive write through 2 levels of helper procs is ALSO blocked!
  r = s.evalChunk("""
var blockedTransitive = 888
helperWrite("/tmp/c.txt")
""")
  doAssert r.status == tsPolicyBlocked
  doAssert "WriteFsEffect" in r.effects.tags
  doAssert "ReadFsEffect" in r.effects.tags
  doAssert readCalls == 2
  doAssert writeCalls == 0

  r = s.evalChunk("blockedTransitive")
  doAssert r.status == tsCompileError

  # Verify raises & canRaiseDefect tracking
  r = s.evalChunk("""
proc mayFail(flag: bool): int =
  if flag: raise newException(ValueError, "bad")
  result = 7
mayFail(false)
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 7
  doAssert "ValueError" in r.effects.raises
  doAssert r.effects.canRaiseDefect

# =============================================================================
# 6. Runtime exception recovery (unhandled ValueError -> tsRuntimeError, session intact)
# =============================================================================
block runtimeRecovery:
  let s = newTestSession("runtime_recovery.nim")
  defer: s.destroyReplSession()

  var r = s.evalChunk("""
var preserved = 42
proc explode(msg: string): int =
  echo "about to explode"
  raise newException(ValueError, msg)
""")
  doAssert r.status == tsOk, $r.diagnostics

  r = s.evalChunk("""explode("kaboom")""")
  doAssert r.status == tsRuntimeError
  doAssert not r.hasValue
  doAssert r.stdoutBuf == "about to explode\n", "unexpected stdoutBuf: " & repr(r.stdoutBuf)
  var sawKaboom = false
  for d in r.diagnostics:
    if d.severity == Severity.Error and "kaboom" in d.msg and "ValueError" in d.msg:
      sawKaboom = true
  doAssert sawKaboom, "expected ValueError diagnostic, got: " & $r.diagnostics

  # Session remains completely usable and prior globals are intact
  r = s.evalChunk("""
preserved += 8
preserved
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 50

  # Partial state mutation BEFORE a runtime exception stays live and inspectable
  # (honest reporting: no fake runtime rollback and no session poisoning).
  r = s.evalChunk("""
preserved = 51
raise newException(ValueError, "prefix boom")
preserved = 999
""")
  doAssert r.status == tsRuntimeError
  r = s.evalChunk("preserved")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 51
  # Newly introduced `let` bindings from a turn that threw a runtime exception
  # must NOT leak as zero-initialized symbols into subsequent turns.
  r = s.evalChunk("""
let poisonedBinding = explode("boom-on-let")
let neverReached = 999
""")
  doAssert r.status == tsRuntimeError
  r = s.evalChunk("poisonedBinding")
  doAssert r.status == tsCompileError, "poisonedBinding must not leak after tsRuntimeError"
  r = s.evalChunk("neverReached")
  doAssert r.status == tsCompileError, "neverReached must not leak after tsRuntimeError"


  # VmMemLimitError at runtime: partial mutation before hitting limit stays live,
  # returns tsMemoryLimit cleanly without poisoning, and subsequent turns succeed.
  s.setMaxHeapBytes(r.vmHeapBytes + 64 * 1024)
  r = s.evalChunk("""
preserved = 52
var huge = newString(256 * 1024)
""")
  doAssert r.status == tsMemoryLimit, "expected tsMemoryLimit, got: " & $r.status
  doAssert r.diagnostics.len > 0 and "limit" in r.diagnostics[0].msg.toLowerAscii
  r = s.evalChunk("preserved + 1")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 53

  # Pre-execution compile-time VmMemLimitError rolls back tentative bindings cleanly.
  r = s.evalChunk("""
var shouldRollback = 123
static:
  var bigStatic = newString(256 * 1024)
""")
  doAssert r.status == tsMemoryLimit, "expected compile-time tsMemoryLimit, got: " & $r.status
  r = s.evalChunk("shouldRollback")
  doAssert r.status == tsCompileError
  s.setMaxHeapBytes(0)

  # Host callback Defect is contained as tsInternalError (never traps/poisons session).
  let mainMod = s.interp.getMainModule()
  s.implementRoutine(mainMod.owner.name.s, mainMod.name.s, "hostDefect", proc (a: VmArgs) {.gcsafe.} =
    raise newException(AssertionDefect, "simulated host defect")
  )
  r = s.evalChunk("""
proc hostDefect() = discard
preserved = 54
hostDefect()
""")
  doAssert r.status == tsInternalError, "expected tsInternalError, got: " & $r.status
  doAssert r.diagnostics.len > 0 and "simulated host defect" in r.diagnostics[0].msg
  r = s.evalChunk("preserved")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 54

  # Explicit reset() clears live bindings while preserving config, callbacks, and limits.
  s.reset()
  doAssert s.turnIndex == 0
  r = s.evalChunk("preserved")
  doAssert r.status == tsCompileError
  r = s.evalChunk("""
proc hostDefect() = discard
hostDefect()
""")
  doAssert r.status == tsInternalError

# =============================================================================
# 7. stdoutBuf capture, listBindings, formatValueBudgeted, destroyReplSession
# =============================================================================
block introspectionAndCleanup:
  let s = newTestSession("introspect.nim")
  let vmCtx = PCtx(s.interp.getGraph().vm)

  var r = s.evalChunk("""
echo "line 1"
echo "line ", 2
let alpha = 10
var beta = @[1, 2, 3]
type Widget = object
  id: int
  label: string
proc makeWidget(i: int): Widget = Widget(id: i, label: "w" & $i)
template idTpl(x: untyped): untyped = x
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.stdoutBuf == "line 1\nline 2\n", "got stdoutBuf: " & repr(r.stdoutBuf)
  doAssert r.vmHeapBytes > 0

  # Shadow alpha with string; listBindings must show ONLY newest binding for alpha
  r = s.evalChunk("""let alpha = "newest"""")
  doAssert r.status == tsOk

  let bindings = s.listBindings()
  var alphaEntries: seq[tuple[name, kind, typ: string]] = @[]
  var names: seq[string] = @[]
  for b in bindings:
    names.add b.name
    if b.name == "alpha":
      alphaEntries.add b
  doAssert alphaEntries.len == 1, "expected 1 shadowed entry for alpha, got: " & $alphaEntries
  doAssert alphaEntries[0].kind == "let" and alphaEntries[0].typ == "string"
  doAssert "beta" in names
  doAssert "Widget" in names
  doAssert "makeWidget" in names
  doAssert "idTpl" in names

  # Budgeted formatting: huge seq truncation
  r = s.evalChunk("""
var big: seq[int] = @[]
for i in 0 ..< 100: big.add i
big
""")
  doAssert r.status == tsOk and r.hasValue
  let fmtSeq = formatValueBudgeted(r.valueNode, r.valueType, maxItems = 5, maxChars = 200)
  doAssert fmtSeq.startsWith("@[0, 1, 2, 3, 4, ... (95 more)]"), "got: " & fmtSeq
  doAssert "len=100" in fmtSeq
  doAssert fmtSeq.len <= 200

  # Budgeted formatting: huge string truncation
  r = s.evalChunk("""
var sLong = newString(5000)
for i in 0 ..< sLong.len: sLong[i] = 'x'
sLong
""")
  doAssert r.status == tsOk and r.hasValue
  let fmtStr = formatValueBudgeted(r.valueNode, r.valueType, maxItems = 10, maxChars = 120)
  doAssert fmtStr.len <= 120, "fmtStr exceeded maxChars: " & $fmtStr.len
  doAssert "more chars" in fmtStr or "truncated" in fmtStr, "got: " & fmtStr

  # Budgeted formatting: tuple & object
  r = s.evalChunk("""(1, true, 'a', makeWidget(7))""")
  doAssert r.status == tsOk and r.hasValue
  let fmtTup = formatValueBudgeted(r.valueNode, r.valueType)
  doAssert fmtTup == """(1, true, 'a', Widget(id: 7, label: "w7"))""", "got: " & fmtTup

  # Destroy releases all VM memory (0 leaked bytes) and rejects post-destroy calls
  s.destroyReplSession()
  doAssert vmCtx.mem.bytesInUse == 0, "VM leaked bytes: " & $vmCtx.mem.bytesInUse
  # Idempotent second destroy
  s.destroyReplSession()
  var rejected = false
  try:
    discard s.evalChunk("1 + 1")
  except ValueError:
    rejected = true
  doAssert rejected

# =============================================================================
# 8. Extended edge cases: import rollback, template/type/kind shadowing,
#    loop-limit recovery, heap/stack stability, direct trackStmtEffects,
#    and SourceProvider virtual imports
# =============================================================================
block extendedEdgeCases:
  # 8a. Import rollback on compile error & re-import in subsequent turn
  block importRollback:
    let s = newTestSession("import_rollback.nim")
    defer: s.destroyReplSession()

    var r = s.evalChunk("""
import std/sequtils
let bad = nonexistentSymbol
""")
    doAssert r.status == tsCompileError

    # `mapIt` from rolled-back `std/sequtils` must NOT be visible
    r = s.evalChunk("@[1, 2, 3].mapIt(it * 2)")
    doAssert r.status == tsCompileError

    # Re-importing `std/sequtils` in a clean turn works
    r = s.evalChunk("""
import std/sequtils
@[1, 2, 3].mapIt(it * 2)
""")
    doAssert r.status == tsOk, $r.diagnostics
    doAssert r.hasValue
    doAssert formatValueBudgeted(r.valueNode, r.valueType) == "@[2, 4, 6]"

  # 8b. Template shadowing, type shadowing, and proc <-> let kind shadowing
  block kindAndTemplateShadowing:
    let s = newTestSession("kind_shadow.nim")
    defer: s.destroyReplSession()

    var r = s.evalChunk("""
template op(x: int): int = x + 1
type Box = object
  v: int
proc makeOldBox(): Box = Box(v: 9)
proc fn(): int = 1
""")
    doAssert r.status == tsOk, $r.diagnostics

    # Redefine template `op`, type `Box`, and shadow `proc fn` with `let fn`
    r = s.evalChunk("""
template op(x: int): int = x * 100
type Box = object
  label: string
let fn = 99
(op(3), Box(label: "new"), fn, makeOldBox())
""")
    doAssert r.status == tsOk, $r.diagnostics
    doAssert r.hasValue
    doAssert formatValueBudgeted(r.valueNode, r.valueType) ==
      """(300, Box(label: "new"), 99, Box(v: 9))"""

    # Shadow `let fn` back with a `proc fn`
    r = s.evalChunk("""
proc fn(): int = 2
fn()
""")
    doAssert r.status == tsOk, $r.diagnostics
    doAssert r.hasValue and r.valueNode.intVal == 2

  # 8c. Infinite loop protection recovery & repeated eval heap/stack stability
  block loopLimitAndMemoryStability:
    let s = newTestSession("mem_stability.nim")
    defer: s.destroyReplSession()

    let graph = s.interp.getGraph()
    let vmCtx = PCtx(graph.vm)
    var r = s.evalChunk("""
var steady = 7
proc managed(): string =
  result = newString(8192)
  result[0] = 'a'
  result[^1] = 'z'
""")
    doAssert r.status == tsOk, $r.diagnostics

    # Warm up once
    r = s.evalChunk("managed()")
    doAssert r.status == tsOk and r.hasValue and r.valueNode.strVal.len == 8192

    let heapBefore = r.vmHeapBytes
    let stackBefore = vmCtx.mem.stackMark()
    for i in 0 ..< 32:
      r = s.evalChunk("managed()")
      doAssert r.status == tsOk and r.hasValue and r.valueNode.strVal.len == 8192
      doAssert r.vmHeapBytes == heapBefore, "heap grew at iter " & $i
      doAssert vmCtx.mem.stackMark() == stackBefore

    # Trigger loop iteration limit -> tsRuntimeError, then verify clean recovery
    graph.config.maxLoopIterationsVM = 100
    r = s.evalChunk("while true: discard")
    doAssert r.status == tsRuntimeError
    r = s.evalChunk("steady + 1")
    doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 8

  # 8d. Scalar/enum/set/float/array/nil formatting in formatValueBudgeted
  block formatCoverage:
    let s = newTestSession("format_cov.nim")
    defer: s.destroyReplSession()

    var r = s.evalChunk("""
type Color = enum
  cRed, cGreen, cBlue
type Node = ref object
  val: int
(cGreen, {cRed, cBlue}, 3.5, [10, 20, 30], Node(nil))
""")
    doAssert r.status == tsOk, $r.diagnostics
    doAssert r.hasValue
    let formatted = formatValueBudgeted(r.valueNode, r.valueType)
    doAssert formatted == "(cGreen, {cRed, cBlue}, 3.5, [10, 20, 30], nil)", "got: " & formatted

  # 8e. Direct trackStmtEffects check on declaration kinds
  block directTrackStmtEffects:
    let s = newTestSession("track_direct.nim")
    defer: s.destroyReplSession()
    let graph = s.interp.getGraph()
    let mainMod = s.interp.getMainModule()
    let declNode = newNodeI(nkProcDef, unknownLineInfo)
    let (eff, canDefect) = trackStmtEffects(s.semantic, mainMod, declNode, isTopLevel = true)
    doAssert eff == nil and not canDefect
    let (nilEff, nilDefect) = trackStmtEffects(s.semantic, mainMod, nil, isTopLevel = true)
    doAssert nilEff == nil and not nilDefect

  # 8f. SourceProvider integration (virtual module import)
  block sourceProviderRepl:
    let root = getTempDir() / "nimrepl_virtual_sources"
    let vlib = root / "lib"
    let vapp = root / "app"
    let vmain = vapp / "session.nim"
    let vmod = vapp / "vhelper.nim"
    var files = initTable[string, string]()
    for path in walkDirRec(stdlib):
      if path.endsWith(".nim"):
        files[normalizedPath(vlib / relativePath(path, stdlib))] = readFile(path)
    files[normalizedPath(vmod)] = "proc triple*(x: int): int = x * 3\n"

    let provider = SourceProvider(
      exists: proc (path: AbsoluteFile): bool {.gcsafe.} =
        {.cast(gcsafe).}: files.hasKey(normalizedPath(path.string)),
      read: proc (path: AbsoluteFile): string {.gcsafe.} =
        {.cast(gcsafe).}:
          let k = normalizedPath(path.string)
          if not files.hasKey(k): raise newException(IOError, "missing: " & k)
          files[k],
      canonicalize: proc (path: AbsoluteFile): AbsoluteFile {.gcsafe.} =
        doAssert not path.isEmpty
        AbsoluteFile(normalizedPath(path.string))
    )
    let s = createReplSession(
      scriptName = vmain,
      searchPaths = [vlib, vlib / "pure", vlib / "core"],
      defines = @[("noSignalHandler", "true")],
      sourceProvider = provider
    )
    defer: s.destroyReplSession()

    var r = s.evalChunk("""
import ./vhelper
triple(14)
""")
    doAssert r.status == tsOk, $r.diagnostics
    doAssert r.hasValue and r.valueNode.intVal == 42

# =============================================================================
# 9. Virtual package mapping (zero .nimble files) & module hot-reload
#    (`SourceProvider.packageName`, `invalidateModule`, `getPrefixDir`)
# =============================================================================
block virtualPackageAndHotReload:
  let vroot = getTempDir() / "nimrepl_hotreload_vpkg"
  let vlib = vroot / "lib"
  let vapp = vroot / "app"
  let vmain = vapp / "session.nim"
  let vhelpers = vapp / "myhelpers.nim"
  let vmod = vapp / "my_mod.nim"
  let vleaf = vapp / "leaf.nim"
  let vmid = vapp / "mid.nim"

  var files = initTable[string, string]()
  for path in walkDirRec(stdlib):
    if path.endsWith(".nim"):
      files[normalizedPath(vlib / relativePath(path, stdlib))] = readFile(path)

  # ZERO .nimble files anywhere in `files`!
  files[normalizedPath(vhelpers)] = """
const ver* = "v1"
var state* = 10
type Rec* = object
  a*: int
proc greet*(): string = "v1"
proc makeRec*(): Rec = Rec(a: state)
"""
  files[normalizedPath(vmod)] = """
proc hostDouble*(x: int): int =
  discard
proc callHost*(x: int): int = hostDouble(x) + 1
"""
  files[normalizedPath(vleaf)] = "proc leafVal*(): int = 100\n"
  files[normalizedPath(vmid)] = """
import ./leaf
proc midVal*(): int = leafVal() + 5
"""

  let provider = SourceProvider(
    exists: proc (path: AbsoluteFile): bool {.gcsafe.} =
      {.cast(gcsafe).}: files.hasKey(normalizedPath(path.string)),
    read: proc (path: AbsoluteFile): string {.gcsafe.} =
      {.cast(gcsafe).}:
        let k = normalizedPath(path.string)
        if not files.hasKey(k):
          raise newException(IOError, "missing: " & k)
        files[k],
    canonicalize: proc (path: AbsoluteFile): AbsoluteFile {.gcsafe.} =
      doAssert not path.isEmpty
      AbsoluteFile(normalizedPath(path.string)),
    packageName: proc (path: AbsoluteFile): string {.gcsafe.} =
      {.cast(gcsafe).}:
        if normalizedPath(path.string).startsWith(normalizedPath(vapp)):
          return "virtual"
        return ""
  )

  let sess = createReplSession(
    scriptName = vmain,
    searchPaths = [vlib, vlib / "pure", vlib / "core", vapp],
    defines = @[("noSignalHandler", "true")],
    sourceProvider = provider
  )
  defer: sess.destroyReplSession()

  # 9a. Verify getPrefixDir works safely without host getAppDir()
  let conf = sess.interp.getGraph().config
  doAssert getPrefixDir(conf) == AbsoluteDir(normalizedPath(vroot))

  # 9b. Verify implementRoutine("virtual", "my_mod", ...) works with ZERO .nimble files
  sess.implementRoutine("virtual", "my_mod", "hostDouble", proc (a: VmArgs) {.gcsafe.} =
    {.cast(gcsafe).}:
      setResult(a, getInt(a, 0) * 2)
  )
  var r = sess.evalChunk("""
import my_mod
callHost(20)
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 41

  # 9c. Define unrelated REPL binding `kept = 42`, import myhelpers v1, check v1 behavior
  r = sess.evalChunk("""
let kept = 42
import myhelpers
(greet(), ver, makeRec().a)
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue
  doAssert formatValueBudgeted(r.valueNode, r.valueType) == """("v1", "v1", 10)"""

  # 9d. Overwrite myhelpers with v2 (updated proc, new proc, updated const/var/object layout),
  #     invalidate, re-import, and verify v2 + intact `kept == 42`
  files[normalizedPath(vhelpers)] = """
const ver* = "v2"
var state* = 99
type Rec* = object
  a*: int
  b*: string
proc greet*(): string = "v2"
proc extra*(x: int): int = x * 3
proc makeRec*(): Rec = Rec(a: state, b: "ok")
"""
  doAssert sess.invalidateModule("myhelpers")
  # Nonexistent / protected modules return false cleanly
  doAssert not sess.invalidateModule("no_such_module_xyz")
  doAssert not sess.invalidateModule("system")

  r = sess.evalChunk("""
import myhelpers
(greet(), extra(7), kept, ver, makeRec())
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue
  doAssert formatValueBudgeted(r.valueNode, r.valueType) ==
    """("v2", 21, 42, "v2", Rec(a: 99, b: "ok"))""",
    "got: " & formatValueBudgeted(r.valueNode, r.valueType)

  # Verify cached diagnostic source lines refreshed to v2
  let helpersIdx = fileInfoIdx(conf, AbsoluteFile(vhelpers))
  doAssert conf.sourceLine(newLineInfo(helpersIdx, 1, 0)) == "const ver* = \"v2\""

  # 9e. Hot-reload a module with host-bridged `implementRoutine` (callbacks remain wired)
  files[normalizedPath(vmod)] = """
proc hostDouble*(x: int): int =
  discard
proc callHost*(x: int): int = hostDouble(x) + 10
"""
  doAssert sess.invalidateModule("my_mod")
  r = sess.evalChunk("""
import my_mod
callHost(20)
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 50

  # 9f. Transitive invalidation: mid imports leaf; updating leaf & invalidating leaf
  #     recompiles both leaf and mid on next `import mid`
  r = sess.evalChunk("""
import mid
midVal()
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 105

  files[normalizedPath(vleaf)] = "proc leafVal*(): int = 200\n"
  doAssert sess.invalidateModule("leaf")
  r = sess.evalChunk("""
import mid
(midVal(), kept)
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue
  doAssert formatValueBudgeted(r.valueNode, r.valueType) == "(205, 42)"

# --- 10. Cooperative soft VM step budget (honest non-poisoning tsStepLimit) ---
block:
  let sess = createReplSession("repl_steps.nim", [stdLib], maxSteps = 50_000)
  defer: destroyReplSession(sess)

  doAssert sess.maxSteps == 50_000

  # 10a. Normal turn succeeds and reports positive stepsExecuted
  var r = sess.evalChunk("""
var ticks = 0
ticks = 10
ticks
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal == 10
  doAssert r.stepsExecuted > 0 and r.stepsExecuted <= 50_000

  # 10b. Infinite loop hits tsStepLimit without poisoning or rolling back `ticks`
  r = sess.evalChunk("""
while true:
  inc ticks
""")
  doAssert r.status == tsStepLimit, "expected tsStepLimit, got: " & $r.status
  doAssert r.stepsExecuted > 50_000
  doAssert r.diagnostics.len > 0

  # 10c. Next turn inspects live mutated `ticks` (> 10) and continues normally
  r = sess.evalChunk("ticks")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.intVal > 10,
    "expected ticks > 10 after partial execution, got: " & $r.valueNode.intVal
  let afterLimit = r.valueNode.intVal

  # 10d. Compile-time infinite loop (`static:`) hits tsStepLimit with pre-exec rollback
  r = sess.evalChunk("""
let shouldRollback = 999
static:
  while true:
    discard
""")
  doAssert r.status == tsStepLimit, "expected compile-time tsStepLimit, got: " & $r.status
  r = sess.evalChunk("shouldRollback")
  doAssert r.status == tsCompileError, "shouldRollback must not leak after compile-time step limit"
  r = sess.evalChunk("ticks")
  doAssert r.status == tsOk and r.valueNode.intVal == afterLimit

  # 10e. setMaxSteps updates dynamically and reset() preserves maxSteps
  sess.setMaxSteps(20_000)
  doAssert sess.maxSteps == 20_000
  sess.reset()
  doAssert sess.maxSteps == 20_000
  r = sess.evalChunk("while true: discard")
  doAssert r.status == tsStepLimit
  doAssert r.stepsExecuted > 20_000

  # 10f. Disabling step limit (`maxSteps = 0`) leaves stepsExecuted == 0
  sess.setMaxSteps(0)
  r = sess.evalChunk("1 + 2")
  doAssert r.status == tsOk and r.valueNode.intVal == 3
  doAssert r.stepsExecuted == 0

# 11. Session introspection (`listSymbols`, `inspectSymbol`)
block:
  let sess = createReplSession("repl_introspect.nim", [stdLib])
  defer: sess.destroyReplSession()

  # Empty session has zero user-defined symbols (no system/internal clutter)
  doAssert sess.listSymbols().len == 0
  doAssert not sess.inspectSymbol("nonexistent").found

  var r = sess.evalChunk("""
import std/macros

type
  Point = object
    x*, y*: int
  CustomEffect = object of RootEffect

const MagicConst = 1337
const MagicArr = [10, 20, 30]
var counter = 41
let greeting = "hello world"
var uninitSeq: seq[int]

proc bump(delta: int): int {.tags: [CustomEffect].} =
  counter += delta
  counter

func pureDouble(x: int): int = x * 2
template twice(body: untyped): untyped = (body; body)
macro makeTag(): untyped = newLit("macro_ok")

discard bump(1)
""")
  doAssert r.status == tsOk, $r.diagnostics

  let syms = sess.listSymbols()
  var names: seq[string] = @[]
  for si in syms:
    doAssert si.found
    names.add si.name
  for expected in ["MagicArr", "MagicConst", "Point", "bump", "counter",
                   "greeting", "makeTag", "pureDouble", "twice", "uninitSeq"]:
    doAssert expected in names, "missing symbol in listSymbols: " & expected & " got: " & $names

  # Live mutated var shows updated value (42, not 41)
  let cInfo = sess.inspectSymbol("counter")
  doAssert cInfo.found
  doAssert cInfo.kind == "var"
  doAssert cInfo.typeRepr == "int"
  doAssert cInfo.valueRepr == "42", "got: " & cInfo.valueRepr

  # Let and const (scalar + aggregate) show formatted values
  let gInfo = sess.inspectSymbol("greeting")
  doAssert gInfo.found and gInfo.kind == "let"
  doAssert gInfo.valueRepr == "\"hello world\""

  let mInfo = sess.inspectSymbol("MagicConst")
  doAssert mInfo.found and mInfo.kind == "const"
  doAssert mInfo.valueRepr == "1337", "got: " & mInfo.valueRepr

  let aInfo = sess.inspectSymbol("MagicArr")
  doAssert aInfo.found and aInfo.kind == "const"
  doAssert aInfo.valueRepr == "[10, 20, 30]", "got: " & aInfo.valueRepr

  # Uninitialized seq never traps
  let uInfo = sess.inspectSymbol("uninitSeq")
  doAssert uInfo.found and uInfo.kind == "var"

  # Proc reports tags/effects summary
  let pInfo = sess.inspectSymbol("bump")
  doAssert pInfo.found and pInfo.kind == "proc"
  doAssert "CustomEffect" in pInfo.effectsRepr,
    "expected CustomEffect in effectsRepr, got: " & pInfo.effectsRepr

  # Macro, template, type, and style-insensitive lookup
  doAssert sess.inspectSymbol("makeTag").found and sess.inspectSymbol("makeTag").kind == "macro"
  doAssert sess.inspectSymbol("make_tag").found and sess.inspectSymbol("make_tag").name == "makeTag"
  doAssert sess.inspectSymbol("twice").found and sess.inspectSymbol("twice").kind == "template"
  doAssert sess.inspectSymbol("Point").found and sess.inspectSymbol("Point").kind == "type"

  # Shadowing updates live symbol metadata & value
  r = sess.evalChunk("var counter = \"shadowed\"")
  doAssert r.status == tsOk, $r.diagnostics
  let c2 = sess.inspectSymbol("counter")
  doAssert c2.found and c2.typeRepr == "string" and c2.valueRepr == "\"shadowed\""

  # Budgeted formatting truncates large sequences safely
  r = sess.evalChunk("""
var bigList: seq[int] = @[]
for i in 0 ..< 200: bigList.add i
""")
  doAssert r.status == tsOk, $r.diagnostics
  let bInfo = sess.inspectSymbol("bigList", maxItems = 5, maxChars = 120)
  doAssert bInfo.found and bInfo.kind == "var"
  doAssert bInfo.valueRepr.len <= 120 and "more" in bInfo.valueRepr,
    "expected budgeted truncation, got: " & bInfo.valueRepr

  # Failed pre-execution turn does not pollute live symbol table
  r = sess.evalChunk("var badGhost: int = \"nope\"")
  doAssert r.status == tsCompileError
  doAssert not sess.inspectSymbol("badGhost").found

  # Reset clears all user symbols
  sess.reset()
  doAssert sess.listSymbols().len == 0
  doAssert not sess.inspectSymbol("counter").found

# ---------------------------------------------------------------------------
# 12. Stdlib pre-warming (`preloadModules`), runtime reconfiguration, and fast
#     sound `reset()` reusing pre-compiled stdlib modules
# ---------------------------------------------------------------------------
block testPreloadAndFastReset:
  let stdlib = findNimStdLibCompileTime()
  var vfsFiles = newTable[string, string]()
  vfsFiles["/vfs/dynmod.nim"] = "proc version*(): int = 1\n"

  proc makeTestProvider(files: TableRef[string, string]): SourceProvider =
    SourceProvider(
      canonicalize: proc (p: AbsoluteFile): AbsoluteFile {.gcsafe.} = p,
      exists: proc (p: AbsoluteFile): bool {.gcsafe.} =
        let s = p.string
        if files != nil and files.hasKey(s): return true
        fileExists(s),
      read: proc (p: AbsoluteFile): string {.gcsafe.} =
        let s = p.string
        if files != nil and files.hasKey(s): return files[s]
        readFile(s)
    )

  # Start with pure stdlib-only provider (simulating Wizer build-time snapshot).
  var sess = createReplSession(
    "repl_preload.nim",
    @[stdlib],
    sourceProvider = makeTestProvider(nil)
  )
  let hotMods = @[
    "std/macros", "std/strutils", "std/sequtils", "std/tables", "std/sets",
    "std/options", "std/math", "std/algorithm", "std/hashes", "std/json",
    "std/strformat", "std/parseutils", "std/unicode", "std/bitops", "std/sugar"
  ]
  let warmed = sess.preloadModules(hotMods)
  doAssert warmed.len == hotMods.len,
    "expected all " & $hotMods.len & " modules warmed, got " & $warmed.len & ": " & $warmed
  doAssert sess.preloadedModules().len == hotMods.len

  # Namespace MUST stay 100% clean after preloading.
  doAssert sess.listSymbols().len == 0
  doAssert sess.listBindings().len == 0

  # Unimported stdlib symbols must NOT leak into REPL scope before `import`.
  var r = sess.evalChunk("toUpperAscii(\"abc\")")
  doAssert r.status == tsCompileError

  # Now attach a live VFS sourceProvider + search path + limits (runtime attach).
  sess.setSourceProvider(makeTestProvider(vfsFiles))
  sess.addSearchPath("/vfs")
  sess.setMaxSteps(200_000)

  # Import all warmed modules and use them + VFS module + user bindings + macrocache.
  r = sess.evalChunk("""
import std/[macros, strutils, sequtils, tables, sets, options, math, algorithm,
            hashes, json, strformat, parseutils, unicode, bitops, sugar, macrocache]
import dynmod

const mc = CacheCounter"preload_test_cnt"
static: inc mc

type UserBox = object
  val: int

var userVar = 100
var bigBuf = newSeq[int](1000)
let j = %*{"k": toUpperAscii("nim"), "v": version(), "pop": countSetBits(0b10110)}
proc userFn(x: int): int = x + userVar
macro userMac(): untyped = newLit(777)

let jk = j["k"].getStr
let jv = j["v"].getInt
let jp = j["pop"].getInt
fmt"{jk}:{jv}:{jp}:{userFn(23)}:{userMac()}:{mc.value}"
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.strVal == "NIM:1:3:123:777:1",
    "unexpected preloaded eval result: " & (if r.hasValue: r.valueNode.strVal else: "<none>")
  doAssert sess.vmCtx().mem.bytesInUse > 0

  # Fast reset must wipe 100% of user state, VFS modules, macrocache, and VM heap
  # while keeping preloaded stdlib modules compiled in ModuleGraph.
  vfsFiles["/vfs/dynmod.nim"] = "proc version*(): int = 2\n"
  sess.reset()

  doAssert sess.listSymbols().len == 0
  doAssert sess.listBindings().len == 0
  doAssert sess.vmCtx().mem.bytesInUse == 0,
    "expected 0 VM heap bytes after reset, got: " & $sess.vmCtx().mem.bytesInUse

  # Prior user bindings, macros, types, and imports must be gone.
  doAssert sess.evalChunk("userVar").status == tsCompileError
  doAssert sess.evalChunk("userFn(1)").status == tsCompileError
  doAssert sess.evalChunk("userMac()").status == tsCompileError
  doAssert sess.evalChunk("var b: UserBox").status == tsCompileError
  doAssert sess.evalChunk("toUpperAscii(\"x\")").status == tsCompileError

  # Preloaded stdlib imports STILL work immediately after fast reset, VFS module
  # re-reads v2 cleanly, and macrocache counter starts fresh from 0 -> 1.
  r = sess.evalChunk("""
import std/[strutils, tables, json, macrocache]
import dynmod
const mc2 = CacheCounter"preload_test_cnt"
static: inc mc2
let j2 = %*{"name": toUpperAscii("reset"), "ver": version(), "cnt": mc2.value}
j2["name"].getStr & ":" & $j2["ver"].getInt & ":" & $j2["cnt"].getInt
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.strVal == "RESET:2:1",
    "unexpected post-reset result: " & (if r.hasValue: r.valueNode.strVal else: "<none>")

  # Explicit fullReset also works cleanly.
  sess.fullReset()
  doAssert sess.preloadedModules().len == 0
  doAssert sess.listSymbols().len == 0
  r = sess.evalChunk("1 + 2")
  doAssert r.status == tsOk and r.hasValue and r.valueNode.intVal == 3


block:
  # Regression: top-level `for` loop vars (`skForVar`) and loop-declared
  # managed globals (`pVarTopLevel`) referenced by closures in `emRepl`.
  let sess = createReplSession("repl_loop_closures.nim", [stdLib])
  defer: sess.destroyReplSession()
  var r = sess.evalChunk("""
import std/[tables, hashes]
type DistinctPath = distinct string
proc `==`(a, b: DistinctPath): bool {.borrow.}
proc `$`(a: DistinctPath): string {.borrow.}
proc hash(a: DistinctPath): Hash {.borrow.}

var byFile = initOrderedTable[DistinctPath, seq[int]]()
byFile[DistinctPath("alpha.py")] = @[1, 2]
byFile[DistinctPath("beta.py")] = @[3]

var outPairs: seq[string] = @[]
for path, xs in byFile.pairs:
  let pCopy = path
  let f = proc(x: DistinctPath): bool = x == path
  let g = proc(x: DistinctPath): bool = x == pCopy
  doAssert f(path), "skForVar closure mismatch for " & $path
  doAssert g(path), "loop copy closure mismatch for " & $path
  doAssert not f(DistinctPath("other.py"))
  outPairs.add($path & ":" & $xs.len)
outPairs
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.len == 2
  doAssert r.valueNode[0].strVal == "alpha.py:2"
  doAssert r.valueNode[1].strVal == "beta.py:1"

  # Pure `while` loop with managed string captured by closure (no UAF/double-free)
  r = sess.evalChunk("""
let items = @["first.nim", "second.nim"]
var idx = 0
var seen: seq[string] = @[]
while idx < items.len:
  let cur = items[idx]
  let f = proc(): string = cur
  doAssert cur == items[idx]
  doAssert f() == items[idx]
  seen.add(f())
  inc idx
seen
""")
  doAssert r.status == tsOk, $r.diagnostics
  doAssert r.hasValue and r.valueNode.len == 2
  doAssert r.valueNode[0].strVal == "first.nim"
  doAssert r.valueNode[1].strVal == "second.nim"

block:
  # Regression: `{.secret.}` custom pragma redaction in listSymbols/inspectSymbol
  let sess = createReplSession("repl_secret_redaction.nim", [stdLib])
  defer: sess.destroyReplSession()

  let r = sess.evalChunk("""
template secret() {.pragma.}

type
  ApiToken {.secret.} = object
    raw: string
  Credentials = object
    user: string
    password {.secret.}: string
    token: ApiToken

let creds = Credentials(
  user: "alice",
  password: "s3cr3t-password-value",
  token: ApiToken(raw: "tok-super-secret-999")
)
let directTok = ApiToken(raw: "direct-secret-token")
""")
  doAssert r.status == tsOk, $r.diagnostics

  let cInfo = sess.inspectSymbol("creds")
  doAssert cInfo.found
  doAssert "alice" in cInfo.valueRepr, "expected non-secret field visible: " & cInfo.valueRepr
  doAssert "password: [redacted]" in cInfo.valueRepr, "expected secret field redacted: " & cInfo.valueRepr
  doAssert "token: [redacted]" in cInfo.valueRepr, "expected secret-typed field redacted: " & cInfo.valueRepr
  doAssert "s3cr3t-password-value" notin cInfo.valueRepr
  doAssert "tok-super-secret-999" notin cInfo.valueRepr

  let tInfo = sess.inspectSymbol("directTok")
  doAssert tInfo.found
  doAssert tInfo.valueRepr == "[redacted]", "expected secret object type redacted: " & tInfo.valueRepr
  doAssert "direct-secret-token" notin tInfo.valueRepr

  let syms = sess.listSymbols()
  var sawCreds = false
  var sawTok = false
  for sym in syms:
    doAssert "s3cr3t-password-value" notin sym.valueRepr
    doAssert "tok-super-secret-999" notin sym.valueRepr
    doAssert "direct-secret-token" notin sym.valueRepr
    if sym.name == "creds":
      sawCreds = true
      doAssert "password: [redacted]" in sym.valueRepr
      doAssert "token: [redacted]" in sym.valueRepr
    elif sym.name == "directTok":
      sawTok = true
      doAssert sym.valueRepr == "[redacted]"
  doAssert sawCreds and sawTok


block: # selectProc / callProc direct VM invocation & containment
  let sess = createReplSession("callproc_test.nim", searchPaths, maxSteps = 50_000)
  defer: sess.destroyReplSession()

  let r0 = sess.evalChunk("""
var acc = 0
proc onEvent*(kind: int; msg: string): string =
  acc += kind
  echo "ev:", kind, ":", msg
  result = $acc & ":" & msg

proc boom*() =
  raise newException(ValueError, "kaboom")

proc spin*() =
  while true:
    inc acc
""")
  doAssert r0.status == tsOk, $r0.diagnostics

  let pOnEvent = sess.selectProc("onEvent")
  let pBoom = sess.selectProc("boom")
  let pSpin = sess.selectProc("spin")
  doAssert pOnEvent != nil and pBoom != nil and pSpin != nil
  doAssert sess.selectProc("doesNotExist") == nil

  let c1 = sess.callProc(pOnEvent, [newIntNode(nkIntLit, 10), newStrNode(nkStrLit, "hello")])
  doAssert c1.status == tsOk, $c1.diagnostics
  doAssert c1.hasValue and c1.valueNode.strVal == "10:hello"
  doAssert "ev:10:hello" in c1.stdoutBuf

  let c2 = sess.callProc(pOnEvent, [newIntNode(nkIntLit, 5), newStrNode(nkStrLit, "world")])
  doAssert c2.status == tsOk and c2.valueNode.strVal == "15:world"

  let cBoom = sess.callProc(pBoom)
  doAssert cBoom.status == tsRuntimeError
  doAssert cBoom.diagnostics.len > 0 and "kaboom" in cBoom.diagnostics[0].msg

  let cSpin = sess.callProc(pSpin)
  doAssert cSpin.status == tsStepLimit

  # Session remains healthy after both exception and step-limit bailout.
  let c3 = sess.callProc(pOnEvent, [newIntNode(nkIntLit, 1), newStrNode(nkStrLit, "ok")])
  doAssert c3.status == tsOk and c3.valueNode.strVal.endsWith(":ok")

block scanTopLevelStmtTests:
  # Incomplete inputs wait for more bytes
  doAssert scanTopLevelStmt("").status == ssIncomplete
  doAssert scanTopLevelStmt("   # just a comment\n").status == ssIncomplete
  doAssert scanTopLevelStmt("echo 1").status == ssIncomplete
  doAssert scanTopLevelStmt("if true:\n  echo 1\n").status == ssIncomplete
  doAssert scanTopLevelStmt("proc f() =\n  let s = \"a;b").status == ssIncomplete
  doAssert scanTopLevelStmt("echo (1 + 2").status == ssIncomplete
  # Semicolon inside string or comment must NOT flush early
  doAssert scanTopLevelStmt("let s = \"a;b\"\n").status == ssIncomplete
  doAssert scanTopLevelStmt("let x = 1 # ;\n").status == ssIncomplete

  # Zero-lookahead semicolon flushes (even when ';' is the very last byte!)
  let s1 = scanTopLevelStmt("echo 1;")
  doAssert s1.status == ssComplete and s1.flushedBySemi and s1.endByte == 7 and s1.nodeKind == "nkCommand"

  let s2 = scanTopLevelStmt("if true:\n  echo 1\n;")
  doAssert s2.status == ssComplete and s2.flushedBySemi and s2.endByte == "if true:\n  echo 1\n;".len and s2.nodeKind == "nkIfStmt"

  let s3 = scanTopLevelStmt("proc f(x: int): int =\n  result = x * 2\n;")
  doAssert s3.status == ssComplete and s3.flushedBySemi and s3.nodeKind == "nkProcDef"

  let s4 = scanTopLevelStmt("type E = enum a, b;")
  doAssert s4.status == ssComplete and s4.flushedBySemi and s4.nodeKind == "nkTypeSection"

  # Inline ';' inside single-line suite must not prematurely cut; column-0 ';' cuts cleanly
  let s5 = scanTopLevelStmt("if true: discard; echo 1\n;\necho 999;")
  doAssert s5.status == ssComplete and s5.flushedBySemi and s5.nodeKind == "nkIfStmt"
  doAssert s5.endByte == "if true: discard; echo 1\n;".len

  # Exact cut offset when speculative text follows ';' in same chunk
  let s6 = scanTopLevelStmt("echo 1; echo 2")
  doAssert s6.status == ssComplete and s6.flushedBySemi and s6.endByte == 7

  # Next top-level statement also seals previous statement cleanly
  let s7 = scanTopLevelStmt("let a = 1\nlet b = 2")
  doAssert s7.status == ssComplete and not s7.flushedBySemi and s7.endByte == 10

  # Hard syntax error strictly before EOF reports ssSyntaxError
  let s8 = scanTopLevelStmt("let = = 1\n;")
  doAssert s8.status == ssSyntaxError and s8.errorMsg.len > 0

echo "nimrepl passed"
