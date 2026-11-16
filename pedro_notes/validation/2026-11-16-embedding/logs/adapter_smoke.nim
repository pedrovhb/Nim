import vmlab/session
import compiler/vmmem
import std/os

let sourcePath = currentSourcePath().parentDir / "adapter_source.nim"
for nimscript in [false, true]:
  let vmSession = newSession(sourcePath, nimscript = nimscript)
  vmSession.eval(readFile(sourcePath))
  doAssert vmSession.evalExpression("add(55)").intVal == 65
  doAssert vmSession.evalExpression("add()").intVal == 66
  doAssert vmSession.evalExpression("identity(23)").intVal == 23
  doAssert vmSession.evalExpression("touch()").kind == nkEmpty
  doAssert vmSession.evalExpression("block:\n  let offset = 1\n  total + offset").intVal == 68
  doAssert vmSession.evalExpression("getCurrentDir()").strVal == getCurrentDir()
  doAssert vmSession.evalExpression("getTime().toUnix > 0").intVal == 1
  let retained = vmSession.evalExpression("text()")
  doAssert retained.strVal == "hello"
  let context = vmSession.context
  let before = context.mem.bytesInUse
  for attempt in 0..<16:
    doAssert vmSession.evalExpression("add(0)").intVal == 67
    doAssert vmSession.evalExpression("text()").strVal == "hello"
    doAssert context.mem.bytesInUse == before
  vmSession.dispose()
  doAssert context.mem.bytesInUse == 0
  doAssert retained.strVal == "hello"
  echo "lab expression adapter smoke passed"
