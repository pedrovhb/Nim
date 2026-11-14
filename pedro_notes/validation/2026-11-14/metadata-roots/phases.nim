## Isolate constructor, semantic loading and execution costs in fresh processes.
import compiler/[nimeval, llstream, ast]
import std/[json, os, strutils]

proc oneLifetime(mode: string) =
  let library = findNimStdLibCompileTime()
  let interpreter = createInterpreter(getCurrentDir() / "metadata_phase_probe.nim",
    [library, library / "pure", library / "core"])
  case mode
  of "constructor": discard
  of "empty": interpreter.evalScript(llStreamOpen("discard"))
  of "source":
    interpreter.evalScript(llStreamOpen("var value* = newSeq[int](4096)\nproc count*(): int = value.len"))
  of "call":
    interpreter.evalScript(llStreamOpen("var value* = newSeq[int](4096)\nproc count*(): int = value.len"))
    doAssert interpreter.callRoutine(interpreter.selectRoutine("count"), []).intVal == 4096
  else: raise newException(ValueError, "unknown phase mode")
  destroyInterpreter(interpreter)

let mode = if paramCount() > 0: paramStr(1) else: "constructor"
let repetitions = if paramCount() > 1: parseInt(paramStr(2)) else: 4
var samples = newJArray()
samples.add %*{"lifetimes": 0, "occupied": getOccupiedMem()}
for iteration in 1..repetitions:
  oneLifetime(mode)
  GC_fullCollect()
  samples.add %*{"lifetimes": iteration, "occupied": getOccupiedMem()}
echo %*{"mode": mode, "nimVersion": NimVersion,
  "metadataCycleTracking": defined(nimCompilerCycleTracking),
  "nodeOwnedComments": defined(nimCompilerOwnedComments),
  "samples": samples}
