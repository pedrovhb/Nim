## Fixed-size sampling avoids retaining a new JSON tree at every observation.
## Build with the selected native host flags, then run in a fresh process.
import compiler/[nimeval, llstream, ast]
import std/[json, os, strutils, monotimes, times]

const maxLifetimes = 128
const script = """
## Repeated lifetime fixture with an exported sequence and routine.
var value* = newSeq[int](4096)
proc count*(): int = value.len
"""

proc oneLifetime(library: string) =
  let interpreter = createInterpreter(getCurrentDir() / "fixed_lifetime_probe.nim",
    [library, library / "pure", library / "core"])
  try:
    interpreter.evalScript(llStreamOpen(script))
    doAssert interpreter.callRoutine(interpreter.selectRoutine("count"), []).intVal == 4096
  finally:
    destroyInterpreter(interpreter)

proc main() =
  let count = if paramCount() > 0: parseInt(paramStr(1)) else: 96
  doAssert count in 1..maxLifetimes
  let library = findNimStdLibCompileTime()
  var occupied: array[maxLifetimes + 1, int]
  var elapsed: array[maxLifetimes + 1, int64]
  GC_fullCollect()
  occupied[0] = getOccupiedMem()
  let started = getMonoTime()
  for index in 1..count:
    oneLifetime(library)
    GC_fullCollect()
    occupied[index] = getOccupiedMem()
    elapsed[index] = (getMonoTime() - started).inNanoseconds

  # Allocate the report only after the complete measurement series.
  var samples = newJArray()
  for index in 0..count:
    samples.add %*{"lifetimes": index, "nativeOccupiedBytes": occupied[index],
      "elapsedNanoseconds": elapsed[index]}
  echo %*{"experiment": "fixed-sample-interpreter-lifetimes",
    "compiler": NimVersion,
    "memoryManager": (when defined(gcOrc): "orc" elif defined(gcRefc): "refc" else: "other"),
    "astCycleTracking": defined(nimCompilerCycleTracking),
    "nodeOwnedComments": defined(nimCompilerOwnedComments),
    "noOrcGenerations": defined(nimOrcNoGen),
    "samples": samples,
    "note": "fresh process; fixed-size native sample arrays; create/eval/call/destroy and GC_fullCollect after every lifetime; JSON created only after all samples"}

main()
