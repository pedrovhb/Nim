import compiler/[ast, condsyms, idents, llstream, modulegraphs, modules,
                 nimeval, options, pathutils, pipelines, vm, vmdef]
import std/os
when defined(namedFieldControl):
  import compiler/astalgo
else:
  import compiler/vmconv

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
let mainModule = graph.makeModule(currentSourcePath().parentDir / "object_script.nim")
mainModule.incl sfMainModule
let idgen = idGeneratorFromModule(mainModule)
let context = newCtx(mainModule, identifiers, graph, idgen)
context.mode = emRepl
context.registerAdditionalOps()
graph.vm = context
graph.setPipeLinePass(EvalPass)
graph.compilePipelineSystemModule()
let input = llStreamOpen("type Record* = object\n  count*: int\nproc total*(record: Record): int = record.count\n")
discard processPipelineModule(graph, mainModule, idgen, input)
llStreamClose(input)
var entry: PSym
for symbol in allSyms(graph, mainModule):
  if symbol.name.s == "total": entry = symbol
type Record = object
  count: int
when defined(namedFieldControl):
  let field = lookupInRecord(entry.typ[1].n, getIdent(identifiers, "count"))
  let value = newTree(nkObjConstr, newNode(nkEmpty),
    newTree(nkExprColonExpr, newSymNode(field), newIntNode(nkIntLit, 7)))
else:
  let value = toLit(Record(count: 7))
echo context.execProc(entry, [value]).intVal
