discard """
  output: "VM storage disposal and interpreter lifetime passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import ../../compiler/[ast, lineinfos, llstream, nimeval, options, vm, vmdef, vmmem]
import std/[importutils, os, tables]

privateAccess(Interpreter)

proc exerciseMemory() =
  # Every owned region kind is allocated. Some allocations are explicitly
  # freed first, while borrowed native storage must survive the final teardown.
  let before = getOccupiedMem()
  var memory: VmMemory
  var borrowed = 12345
  memory.registerForeign(addr borrowed, sizeof(borrowed))
  let small = memory.heapAlloc(513)
  let large = memory.heapAlloc(200_000)
  let freedLarge = memory.heapAlloc(100_000)
  doAssert memory.heapDealloc(freedLarge)
  let global = memory.allocGlobal(80_000, 8)
  let constant = memory.allocConst(80_000, 8)
  let stack = memory.pushFrame(StackSegmentSize)
  discard memory.pushFrame(32)
  discard memory.allocBox(200)
  let symbol = PSym(kindImpl: skProc)
  let procedure = memory.procAddress(symbol)
  let node = newIntNode(nkIntLit, 91)
  discard memory.nodeHandle(node)
  discard memory.typeHandle(PType(kind: tyInt))
  doAssert getOccupiedMem() > before + 4 * 1024 * 1024
  doAssert memory.canRead(small, 513)
  doAssert memory.canRead(large, 200_000)
  doAssert memory.canRead(global, 80_000)
  doAssert memory.canRead(constant, 80_000)
  doAssert memory.canRead(stack, 32)
  doAssert memory.getProc(procedure) == symbol

  memory.disposeMemory()
  doAssert memory.bytesInUse == 0
  doAssert memory.nodes.len == 0
  doAssert memory.types.len == 0
  doAssert memory.procs.len == 0
  doAssert memory.stackMark == default(StackMark)
  for address in [small, large, global, constant, stack, procedure]:
    doAssert not memory.canRead(address, 1)
  doAssert not memory.canRead(toAddr(addr borrowed), sizeof(borrowed))
  doAssert borrowed == 12345
  borrowed = 42
  doAssert node.intVal == 91
  # This measures native allocations, not merely the VM's reset counters.
  doAssert getOccupiedMem() <= before + 64 * 1024
  memory.disposeMemory()
  let fresh = memory.heapAlloc(32)
  doAssert memory.canWrite(fresh, 32)
  memory.disposeMemory()

for repetition in 0..<8:
  exerciseMemory()

proc initInterpreter(name: string): Interpreter =
  let standardLibrary = findNimStdLibCompileTime()
  createInterpreter(currentSourcePath().parentDir / name,
    [standardLibrary, currentSourcePath().parentDir,
     standardLibrary / "pure", standardLibrary / "core"])

block retainedValuesAndAliases:
  let interpreter = initInterpreter("destroy_values.nim")
  let alias = interpreter
  let graph = interpreter.graph
  let context = PCtx(graph.vm)
  interpreter.evalScript(llStreamOpen("""
var text* = newString(1_000_000)
text[0] = 'a'
text[^1] = 'z'
proc answer*(): int = 42
"""))
  let symbol = interpreter.selectUniqueSymbol("text")
  let address = context.globalAddrs[symbol.itemId]
  let materialized = interpreter.getGlobalValue(symbol)
  let answer = interpreter.selectRoutine("answer")
  doAssert interpreter.callRoutine(answer, []).intVal == 42
  doAssert context.mem.bytesInUse >= 1_000_000
  for exported in interpreter.exportedSymbols():
    doAssertRaises(ValueError):
      interpreter.destroyInterpreter()
    break
  interpreter.destroyInterpreter()
  doAssert graph.vm == nil
  doAssert graph.config == nil
  doAssert context.graph == nil
  doAssert context.code.len == 0
  doAssert context.globalAddrs.len == 0
  doAssert context.mem.bytesInUse == 0
  doAssert not context.mem.canRead(address, 1)
  doAssert materialized.strVal.len == 1_000_000
  doAssert materialized.strVal[0] == 'a'
  doAssert materialized.strVal[^1] == 'z'
  alias.destroyInterpreter()
  destroyInterpreter(nil)
  doAssertRaises(ValueError):
    discard alias.callRoutine(answer, [])
  doAssertRaises(ValueError):
    discard alias.getGlobalValue(symbol)
  doAssertRaises(ValueError):
    alias.setGlobalValue(symbol, materialized)
  doAssertRaises(ValueError):
    alias.evalScript(llStreamOpen("discard"))
  doAssertRaises(ValueError):
    discard alias.selectRoutine("answer")
  doAssertRaises(ValueError):
    alias.registerErrorHook(nil)
  doAssertRaises(ValueError):
    for exported in alias.exportedSymbols():
      discard

proc callbacksCannotDisposeTheirActiveInterpreter() =
  let interpreter = initInterpreter("destroy_callbacks.nim")
  var deniedCalls = 0
  interpreter.implementRoutine("nim", "destroy_callbacks", "attemptDestroy",
    proc(arguments: VmArgs) {.gcsafe.} =
      try:
        interpreter.destroyInterpreter()
      except ValueError:
        inc deniedCalls
      setResult(arguments, 33))
  interpreter.evalScript(llStreamOpen("""
proc attemptDestroy(): int = -1
const duringSem = attemptDestroy()
var duringLoad* = attemptDestroy()
proc run*(): int = attemptDestroy()
"""))
  doAssert interpreter.getGlobalValue(
    interpreter.selectUniqueSymbol("duringLoad")).intVal == 33
  doAssert interpreter.callRoutine(interpreter.selectRoutine("run"), []).intVal == 33
  doAssert deniedCalls == 3
  interpreter.destroyInterpreter()

proc diagnosticHooksCannotDisposeAnActiveLoad() =
  type ScriptDiagnostic = object of CatchableError
  let interpreter = initInterpreter("destroy_invalid.nim")
  var denied = false
  interpreter.registerErrorHook proc(config: ConfigRef; info: TLineInfo;
      message: string; severity: Severity) {.gcsafe.} =
    if severity == Error and config.errorCounter >= config.errorMax:
      try:
        interpreter.destroyInterpreter()
      except ValueError:
        denied = true
      raise newException(ScriptDiagnostic, message)
  doAssertRaises(ScriptDiagnostic):
    interpreter.evalScript(llStreamOpen("let invalid: int = \"text\""))
  doAssert denied
  # An escaping compiler hook restores the facade activity count, so teardown
  # remains possible even when lower-level compilation state was interrupted.
  interpreter.destroyInterpreter()
  interpreter.destroyInterpreter()

callbacksCannotDisposeTheirActiveInterpreter()
diagnosticHooksCannotDisposeAnActiveLoad()
echo "VM storage disposal and interpreter lifetime passed"
