discard """
  output: "VM process build selection passed"
  joinable: false
  matrix: "-d:nimcore; -d:nimcore -d:nimNoVmProcesses"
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

proc createHost(checkOnly = false): Host =
  let library = findNimStdLibCompileTime()
  result.config = newConfigRef()
  result.config.cmd = if checkOnly: cmdCheck else: cmdInteractive
  result.config.features.incl vmopsDanger
  result.config.structuredErrorHook = proc(config: ConfigRef; info: TLineInfo;
      message: string; severity: Severity) {.gcsafe.} =
    if severity == Error and config.errorCounter >= config.errorMax:
      raise newException(HostFailure, message)
  result.config.writelnHook = proc(output: string) = discard
  initDefines(result.config.symbols)
  defineSymbol(result.config.symbols, "noSignalHandler")
  for directory in [library, library / "pure", library / "core"]:
    result.config.searchPaths.add AbsoluteDir(directory)
  result.config.libpath = AbsoluteDir(library)
  let identifiers = newIdentCache()
  result.graph = newModuleGraph(identifiers, result.config)
  result.graph.connectPipelineCallbacks()
  result.module = result.graph.makeModule(currentSourcePath.parentDir / "process_script.nim")
  result.module.incl sfMainModule
  result.idgen = idGeneratorFromModule(result.module)
  result.context = newCtx(result.module, identifiers, result.graph, result.idgen)
  result.context.mode = emRepl
  result.context.registerAdditionalOps()
  result.graph.vm = result.context
  result.graph.setPipeLinePass(EvalPass)
  result.graph.compilePipelineSystemModule()

proc run(source: string; process = false; checkOnly = false) =
  var host = createHost(checkOnly)
  var diagnostic = ""
  try:
    discard processPipelineModule(host.graph, host.module, host.idgen,
      llStreamOpen(source))
  except HostFailure as error:
    diagnostic = error.msg
  finally:
    disposeMemory(host.context.mem)
  when defined(nimNoVmProcesses):
    if process and not checkOnly:
      doAssert "VM process execution is unavailable in this build" in diagnostic,
        diagnostic
    else:
      doAssert diagnostic.len == 0, diagnostic
  else:
    doAssert diagnostic.len == 0, diagnostic

# Pure evaluation, interpreted exception handling and real filesystem reads remain usable.
run("""
import std/os
doAssert 6 * 7 == 42
try:
  raise newException(ValueError, "handled")
except ValueError:
  discard
doAssert staticRead("tnimeval_processes.nim").len > 0
""")
# gorge/staticExec is the VM opcode path; gorgeEx is a registered callback.
run("doAssert staticExec(\"echo process-control\") == \"process-control\"", process = true)
run("let response = gorgeEx(\"echo process-control\")\ndoAssert response.exitCode == 0\ndoAssert response.output == \"process-control\"", process = true)
run("import std/[osproc, strutils]\nlet response = execCmdEx(\"echo process-control\")\ndoAssert response.exitCode == 0\ndoAssert response.output.strip == \"process-control\"", process = true)
# Checking code must still avoid actually executing the gorge opcode.
run("discard staticExec(\"this-command-must-not-be-executed\")", process = true, checkOnly = true)
# The public NimScript facade also exposes system.exec via rawExec.
block nimScriptExec:
  let library = findNimStdLibCompileTime()
  let interpreter = createInterpreter("process_control.nims",
    [library, library / "pure", library / "core"])
  interpreter.registerErrorHook(proc(config: ConfigRef; info: TLineInfo;
      message: string; severity: Severity) {.gcsafe.} =
    if severity == Error:
      doAssert info.line.int > 0
      raise newException(HostFailure, message))
  var diagnostic = ""
  try:
    interpreter.evalScript(llStreamOpen("exec(\"exit 0\")"))
  except HostFailure as error:
    diagnostic = error.msg
  finally:
    interpreter.destroyInterpreter()
  when defined(nimNoVmProcesses):
    doAssert "VM process execution is unavailable in this build" in diagnostic,
      diagnostic
  else:
    doAssert diagnostic.len == 0, diagnostic

echo "VM process build selection passed"
