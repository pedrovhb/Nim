import compiler/[ast, condsyms, idents, llstream, modulegraphs, modules,
                 nimeval, options, pathutils, pipelines, vm, vmdef]
import std/[os, strutils]

let standardLibrary = findNimStdLibCompileTime()
let config = newConfigRef()
initDefines(config.symbols)
defineSymbol(config.symbols, "nimscript")
for directory in [standardLibrary, standardLibrary / "pure", standardLibrary / "core"]:
  config.searchPaths.add AbsoluteDir(directory)
config.libpath = AbsoluteDir(standardLibrary)
let identifiers = newIdentCache()
let graph = newModuleGraph(identifiers, config)
graph.connectPipelineCallbacks()
let mainModule = graph.makeModule(currentSourcePath().parentDir / "overwrite_script.nim")
mainModule.incl sfMainModule
let idgen = idGeneratorFromModule(mainModule)
let context = newCtx(mainModule, identifiers, graph, idgen)
context.mode = emRepl
context.registerAdditionalOps()
graph.vm = context
graph.setPipeLinePass(EvalPass)
graph.compilePipelineSystemModule()
let input = llStreamOpen("var payload*: string\nproc replace*(value: string) = payload = value\n")
discard processPipelineModule(graph, mainModule, idgen, input)
llStreamClose(input)
var payload, replace: PSym
for symbol in allSyms(graph, mainModule):
  case symbol.name.s
  of "payload": payload = symbol
  of "replace": replace = symbol
  else: discard
let value = newStrNode(nkStrLit, repeat('x', 65_527))
let baseline = context.mem.bytesInUse
for write in 1..3:
  context.setGlobalValue(payload, value)
  echo "direct write ", write, ": ", context.mem.bytesInUse - baseline
for write in 1..3:
  discard context.execProc(replace, [value])
  echo "script assignment ", write, ": ", context.mem.bytesInUse - baseline
