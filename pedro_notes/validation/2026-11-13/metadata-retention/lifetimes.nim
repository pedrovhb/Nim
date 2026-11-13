## Same interpreter workload as vm_disposal_lifetimes.nim, with isolated controls.
import compiler/[nimeval, llstream, ast]
import std/[json, os, strutils]

proc rssKiB(): int =
  when defined(linux):
    for line in readFile("/proc/self/status").splitLines:
      if line.startsWith("VmRSS:"):
        return parseInt(line.splitWhitespace[1])

proc oneLifetime() =
  let library = findNimStdLibCompileTime()
  let interpreter = createInterpreter(getCurrentDir() / "facade_lifetime_probe.nim",
    [library, library / "pure", library / "core"])
  interpreter.evalScript(llStreamOpen("var value* = newSeq[int](4096)\nproc count*(): int = value.len"))
  doAssert interpreter.callRoutine(interpreter.selectRoutine("count"), []).intVal == 4096
  destroyInterpreter(interpreter)
  when defined(vmResetProgram):
    reset(program) # isolation control, not safe general host disposal

var samples = newJArray()
samples.add %*{"sessions": 0, "rssKiB": rssKiB(), "nativeOccupiedBytes": getOccupiedMem()}
for index in 1..12:
  oneLifetime()
  GC_fullCollect()
  when defined(vmRepeatedCollection):
    for pass in 0..<8:
      GC_fullCollect()
  samples.add %*{"sessions": index, "rssKiB": rssKiB(), "nativeOccupiedBytes": getOccupiedMem()}
echo %*{"experiment": "facade-lifetimes", "samples": samples,
  "note": "createInterpreter/evalScript/callRoutine/destroyInterpreter; local references dropped and GC_fullCollect after each lifetime"}
