discard """
  output: "VM entry cleanup passed"
  joinable: "false"
  matrix: "--mm:orc; --mm:refc"
"""

import "../../compiler" / [ast, condsyms, idents, lineinfos, llstream,
  modulegraphs, modules, nimeval, options, pathutils, pipelines, vm, vmdef, vmmem]
import std/[os, strutils]

type
  HostFailure = object of CatchableError
  Host = object
    config: ConfigRef
    graph: ModuleGraph
    module: PSym
    context: PCtx
    idgen: IdGenerator

proc createHost(): Host =
  let library = findNimStdLibCompileTime()
  result.config = newConfigRef()
  result.config.cmd = cmdInteractive
  result.config.structuredErrorHook = proc(config: ConfigRef; info: TLineInfo;
      message: string; severity: Severity) {.gcsafe.} =
    if severity == Error and config.errorCounter >= config.errorMax:
      raise newException(HostFailure, message)
  result.config.writelnHook = proc(output: string) = discard
  initDefines(result.config.symbols)
  defineSymbol(result.config.symbols, "nimscript")
  for directory in [library, library / "pure", library / "core"]:
    result.config.searchPaths.add AbsoluteDir(directory)
  result.config.libpath = AbsoluteDir(library)
  let identifiers = newIdentCache()
  result.graph = newModuleGraph(identifiers, result.config)
  result.graph.connectPipelineCallbacks()
  result.module = result.graph.makeModule(currentSourcePath.parentDir / "unwind_script.nim")
  result.module.incl sfMainModule
  result.idgen = idGeneratorFromModule(result.module)
  result.context = newCtx(result.module, identifiers, result.graph, result.idgen)
  result.context.mode = emRepl
  result.context.registerAdditionalOps()
  result.graph.vm = result.context
  result.graph.setPipeLinePass(EvalPass)
  result.graph.compilePipelineSystemModule()

proc select(host: Host; name: string): PSym =
  for symbol in allSyms(host.graph, host.module):
    if symbol.name.s == name:
      return symbol
  raise newException(ValueError, "missing test routine: " & name)

proc call(host: Host; name: string; args: openArray[PNode] = []): PNode =
  execProc(host.context, host.select(name), args)

proc typedCall(host: Host; name: string): PNode =
  let routine = host.select(name)
  result = newTree(nkCall, newSymNode(routine))
  result.typ = routine.typ.returnType

template expectFailure(body: untyped) =
  block:
    let before = host.context.mem.stackMark()
    var caught = false
    try:
      body
    except CatchableError:
      caught = true
    doAssert caught, astToStr(body)
    doAssert host.context.mem.stackMark() == before

proc main() =
  var host = createHost()
  var nativeEffects = 0
  var recoveredCalls = 0
  let prefix = host.module.owner.name.s & ".unwind_script."
  host.context.registerCallback(prefix & "nativeFailure", proc(arguments: VmArgs) =
    inc nativeEffects
    raise newException(HostFailure, "native callback failed"))
  host.context.registerCallback(prefix & "nativeRecover", proc(arguments: VmArgs) =
    let before = host.context.mem.stackMark()
    try:
      discard host.call("scriptFailure", [newStrNode(nkStrLit, getString(arguments, 0))])
    except CatchableError:
      inc recoveredCalls
    # The outer VM invocation is still active and owns its original frame.
    doAssert host.context.mem.stackMark() == before
    setResult(arguments, 7))
  discard processPipelineModule(host.graph, host.module, host.idgen, llStreamOpen("""
import std/macros
var count* = 0
proc nativeFailure(payload: string): int = 0
proc nativeRecover(payload: string): int = 0
proc good*(): int = count
proc bump*(): int =
  inc count
  count
proc scriptFailure*(payload: string): int =
  inc count
  raise newException(ValueError, "expected script failure")
proc boundsFailure*(payload: string; index: int): int =
  let items = [1, 2]
  items[index] + payload.len
proc callbackFailure*(payload: string): int = nativeFailure(payload)
proc callbackLocalFailure*(): int =
  var local = newString(65527)
  local[0] = 'x'
  nativeFailure(local)
proc outer*(payload: string): int =
  let before = payload.len
  let recovered = nativeRecover(payload)
  before + payload.len + recovered
proc bigFailure*(payload: string): array[8194, int] =
  result[0] = 1
  raise newException(ValueError, "expected boxed result failure")
type Record = object
  count: int
proc invalidSecond*(payload: string; record: Record): int = payload.len + record.count
proc invalidBox*(items: array[4097, string]): int = items[0].len + items[1].len
proc managedResultFailure*(): array[4097, string] =
  result[0] = newString(65527)
  discard nativeFailure("")
type Cell = ref object
  next: Cell
proc cyclic*(): Cell =
  result = Cell()
  result.next = result
proc staticFailure*(): int =
  raise newException(ValueError, "expected static failure")
macro brokenMacro*(argument: untyped): untyped =
  raise newException(ValueError, "expected macro failure")
"""))
  # Including the header and terminator, this payload has an aligned size.
  let payload = newStrNode(nkStrLit, repeat('x', 65527))
  let initialStack = host.context.mem.stackMark()

  for attempt in 0..<3:
    block callerOwnedValues:
      let beforeHeap = host.context.mem.bytesInUse
      expectFailure:
        discard host.call("boundsFailure", [payload, newIntNode(nkIntLit, 9)])
      expectFailure:
        discard host.call("callbackFailure", [payload])
      expectFailure:
        let malformed = newTree(nkObjConstr, newNode(nkEmpty),
          newTree(nkExprColonExpr, newStrNode(nkStrLit, "count"), newIntNode(nkIntLit, 1)))
        discard host.call("invalidSecond", [payload, malformed])
      expectFailure:
        # Conversion allocates the first field before rejecting the second.
        let malformed = newNode(nkBracket)
        malformed.add payload
        malformed.add newIntNode(nkIntLit, 1)
        discard host.call("invalidBox", [malformed])
      expectFailure:
        discard host.call("managedResultFailure")
      doAssert host.context.mem.bytesInUse == beforeHeap
    block scriptFailures:
      let beforeHeap = host.context.mem.bytesInUse
      expectFailure:
        discard host.call("scriptFailure", [payload])
      expectFailure:
        discard host.call("bigFailure", [payload])
      # Exception-reference ownership is separate; these calls must release
      # their 64 KiB arguments even while exception payloads remain retained.
      doAssert host.context.mem.bytesInUse - beforeHeap < 4096
    expectFailure:
      discard host.call("cyclic") # result conversion, after execution returned
    expectFailure:
      discard host.call("callbackLocalFailure")
    # This checks structural unwind only for an interrupted VM-owned local.
    # Arbitrary local destructors are not run by this entry-boundary repair.
    doAssert host.call("outer", [payload]).intVal == 2 * 65527 + 7
    doAssert host.context.mem.stackMark() == initialStack

    block staticState:
      let oldMode = host.context.mode
      let oldSemCtx = host.context.semCtx
      expectFailure:
        discard evalStaticExpr(host.module, host.idgen, host.graph,
                               host.typedCall("staticFailure"), nil)
      doAssert host.context.mode == oldMode
      doAssert host.context.semCtx == oldSemCtx
      evalStaticStmt(host.module, host.idgen, host.graph, newNode(nkStmtList), nil)
      doAssert host.context.mode == oldMode # the empty-code early return too

    block macroState:
      let oldMode = host.context.mode
      let oldCounter = host.config.evalMacroCounter
      let oldNodes = liveNodes(host.context.mem)
      let savedCallsite = newIntNode(nkIntLit, 123)
      host.context.callsite = savedCallsite
      let entry = host.select("brokenMacro")
      let node = newTree(nkCall, newSymNode(entry), newIntNode(nkIntLit, 42))
      expectFailure:
        discard evalMacroCall(host.module, host.idgen, host.graph, new int, node, node, entry)
      doAssert host.context.mode == oldMode
      doAssert host.config.evalMacroCounter == oldCounter
      doAssert host.context.callsite == savedCallsite
      doAssert liveNodes(host.context.mem) == oldNodes

    block topLevelState:
      host.context.oldErrorCount = host.config.errorCounter
      let beforeCount = host.call("good").intVal
      expectFailure:
        discard interpreterCode(host.context,
          newTree(nkDiscardStmt, host.typedCall("staticFailure")))
      doAssert host.context.oldErrorCount == host.config.errorCounter
      discard interpreterCode(host.context,
        newTree(nkDiscardStmt, host.typedCall("bump")))
      doAssert host.call("good").intVal == beforeCount + 1

  doAssert nativeEffects == 9
  doAssert recoveredCalls == 3
  echo "VM entry cleanup passed"

main()
