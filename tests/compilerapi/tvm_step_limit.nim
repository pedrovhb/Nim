discard """
  output: "vm step limit passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import "../../compiler" / [llstream, modulegraphs, nimeval, vmdef, vmmem]
import std/[os, strutils]

const stdLib = currentSourcePath().parentDir.parentDir.parentDir / "lib"

proc testDirectVmStepBudget() =
  let interp = createInterpreter("step_test.nim", [stdLib])
  defer: destroyInterpreter(interp)
  let ctx = PCtx(interp.getGraph().vm)

  # 1. Default maxSteps == 0: zero step counting, normal execution succeeds
  doAssert ctx.maxSteps == 0
  interp.evalScript(llStreamOpen("""
var acc = 0
for i in 1..200:
  acc += i
"""))
  doAssert ctx.stepCount == 0

  # 2. Enforce soft step budget: infinite loop raises VmStepLimitError cleanly
  ctx.maxSteps = 5_000
  ctx.stepCount = 0
  var caught = false
  try:
    interp.evalScript(llStreamOpen("""
var ticks = 0
while true:
  inc ticks
"""))
  except VmStepLimitError as e:
    caught = true
    doAssert "5000" in e.msg
  doAssert caught, "expected VmStepLimitError"
  doAssert ctx.stepCount > 5_000

  # 3. VM stack frames and context remain healthy after VmStepLimitError unwind
  ctx.maxSteps = 100_000
  ctx.stepCount = 0
  interp.evalScript(llStreamOpen("""
proc checkAlive(x: int): int = x * 2 + 1
let okVal = checkAlive(20)
doAssert okVal == 41
"""))
  doAssert ctx.stepCount > 0 and ctx.stepCount <= 100_000

testDirectVmStepBudget()
echo "vm step limit passed"
