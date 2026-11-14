## Isolate the collector's generational pruning from compiler metadata ownership.
import compiler/[nimeval, llstream, ast]
import std/[json, os]

type Sample = object
  lifetime, occupied, rootsBefore, rootsAfter, freedCycles: int

proc oneLifetime() =
  let library = findNimStdLibCompileTime()
  let interpreter = createInterpreter(getCurrentDir() / "collector_lifetime_probe.nim",
    [library, library / "pure", library / "core"])
  interpreter.evalScript(llStreamOpen("var value* = newSeq[int](4096)\nproc count*(): int = value.len"))
  doAssert interpreter.callRoutine(interpreter.selectRoutine("count"), []).intVal == 4096
  destroyInterpreter(interpreter)

var samples: array[13, Sample]
samples[0].occupied = getOccupiedMem()
let manual = paramCount() > 0 and paramStr(1) == "manual"
for index in 1..12:
  if manual: GC_disableOrc()
  oneLifetime()
  samples[index].rootsBefore = GC_prepareOrc()
  GC_fullCollect()
  samples[index].lifetime = index
  samples[index].occupied = getOccupiedMem()
  samples[index].rootsAfter = GC_prepareOrc()
  samples[index].freedCycles = GC_orcStats().freedCyclicObjects
echo %*{"nim": NimVersion, "generational": not defined(nimOrcNoGen),
  "manual": manual, "samples": samples}
