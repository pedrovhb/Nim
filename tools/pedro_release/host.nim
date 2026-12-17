## A trusted runtime script with access to native functions and VM operations.
import std/os
import compiler/[ast, condsyms, idents, llstream, modulegraphs, modules,
                 nimeval, options, pathutils, pipelines, vm, vmdef, vmmem]

proc run(path: string) =
  let lib = findNimStdLibCompileTime()
  let config = newConfigRef()
  config.cmd = cmdInteractive
  config.features.incl {compiletimeFFI, vmopsDanger}
  initDefines(config.symbols)
  defineSymbol(config.symbols, "noSignalHandler")
  config.libpath = AbsoluteDir(lib)
  for directory in [lib, lib / "pure", lib / "core", path.parentDir]:
    config.searchPaths.add AbsoluteDir(directory)
  let cache = newIdentCache()
  let graph = newModuleGraph(cache, config)
  graph.connectPipelineCallbacks()
  let main = graph.makeModule(path)
  main.incl sfMainModule
  let ids = idGeneratorFromModule(main)
  let context = newCtx(main, cache, graph, ids)
  defer: disposeMemory(context.mem)
  context.mode = emRepl
  context.registerAdditionalOps()
  graph.vm = context
  graph.setPipeLinePass(EvalPass)
  graph.compilePipelineSystemModule()
  discard processPipelineModule(graph, main, ids, llStreamOpen(readFile(path)))
  doAssert config.errorCounter == 0

run(absolutePath(paramStr(1)))
