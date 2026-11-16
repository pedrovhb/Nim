discard """
  output: "interpreter std/os path comparisons passed"
  joinable: false
"""

import ../../compiler/[llstream, nimeval, vmdef]
import std/[importutils, os]

privateAccess(Interpreter)

const pathChecks = """
import std/os
doAssert cmpPaths("alpha", "alpha") == 0
doAssert cmpPaths("alpha", "beta") < 0
doAssert cmpPaths("beta", "alpha") > 0
doAssert cmpPaths("one/../two", "two") == 0
when FileSystemCaseSensitive:
  doAssert cmpPaths("Alpha", "alpha") < 0
else:
  doAssert cmpPaths("Alpha", "alpha") == 0
"""

const osChecks = """
let observedCwd* = getCurrentDir()
doAssert absolutePath("child") == observedCwd / "child"
let observedEnv* = getEnv("NIM_COMPILERAPI_PATH_TEST", "missing")
"""

let standardLibrary = findNimStdLibCompileTime()
let paths = [standardLibrary, standardLibrary / "pure", standardLibrary / "core"]

proc check(interpreter: Interpreter; nativeOperations = true) =
  try:
    interpreter.evalScript(llStreamOpen(pathChecks &
      (if nativeOperations: osChecks else: "")))
    if nativeOperations:
      let cwd = interpreter.getGlobalValue(interpreter.selectUniqueSymbol("observedCwd"))
      doAssert cwd.strVal == getCurrentDir()
      let env = interpreter.getGlobalValue(interpreter.selectUniqueSymbol("observedEnv"))
      doAssert env.strVal == getEnv("NIM_COMPILERAPI_PATH_TEST", "missing")
  finally:
    interpreter.destroyInterpreter()

# Public API defaults must work without loading scriptconfig.
check(createInterpreter("embedded_paths.nim", paths))
# Exercise the case-insensitive branch even on case-sensitive build hosts.
check(createInterpreter("embedded_paths_folded.nim", paths,
  defines = @[("nimscript", "true"), ("macosx", "true")]))
# Ordinary Nim source mode retains pure path operations.
check(createInterpreter("embedded_paths_normal.nim", paths,
  defines = @[("noSignalHandler", "true")]), nativeOperations = false)
let unregistered = createInterpreter("embedded_paths_unregistered.nim", paths,
  registerOps = false)
doAssert PCtx(unregistered.graph.vm).callbacks.len == 0
unregistered.evalScript(llStreamOpen("doAssert 20 + 22 == 42"))
unregistered.destroyInterpreter()
echo "interpreter std/os path comparisons passed"
