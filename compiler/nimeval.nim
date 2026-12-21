#
#
#           The Nim Compiler
#        (c) Copyright 2018 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## exposes the Nim VM to clients.
import
  ast, modules, condsyms,
  options, llstream, lineinfos, vm,
  vmdef, vmmem, modulegraphs, idents, pathutils,
  scriptconfig, std/[compilesettings, tables, os]

import pipelines


when defined(nimPreviewSlimSystem):
  import std/[assertions, syncio]

type
  Interpreter* = ref object ## Use Nim as an interpreter with this object
    mainModule: PSym
    graph: ModuleGraph
    scriptName: string
    idgen: IdGenerator
    activeCalls: int

proc requireInterpreter(i: Interpreter) =
  if i == nil or i.graph == nil:
    raise newException(ValueError, "interpreter has been destroyed or is nil")

proc getGraph*(i: Interpreter): ModuleGraph {.inline.} =
  ## Returns the interpreter's underlying `ModuleGraph`.
  requireInterpreter(i)
  result = i.graph

proc getMainModule*(i: Interpreter): PSym {.inline.} =
  ## Returns the interpreter's main module symbol.
  requireInterpreter(i)
  result = i.mainModule

proc getIdgen*(i: Interpreter): IdGenerator {.inline.} =
  ## Returns the interpreter's `IdGenerator`.
  requireInterpreter(i)
  result = i.idgen

proc getScriptName*(i: Interpreter): string {.inline.} =
  ## Returns the interpreter's script name.
  requireInterpreter(i)
  result = i.scriptName

template withActiveInterpreter(i: Interpreter; body: untyped) =
  requireInterpreter(i)
  inc i.activeCalls
  try:
    body
  finally:
    dec i.activeCalls

iterator exportedSymbols*(i: Interpreter): PSym =
  withActiveInterpreter(i):
    assert i.mainModule != nil, "no main module selected"
    for s in modulegraphs.allSyms(i.graph, i.mainModule):
      yield s

proc selectUniqueSymbol*(i: Interpreter; name: string;
                         symKinds: set[TSymKind] = {skLet, skVar}): PSym =
  ## Can be used to access a unique symbol of ``name`` and
  ## the given ``symKinds`` filter.
  requireInterpreter(i)
  assert i.mainModule != nil, "no main module selected"
  let n = getIdent(i.graph.cache, name)
  var it: ModuleIter = default(ModuleIter)
  var s = initModuleIter(it, i.graph, i.mainModule, n)
  result = nil
  while s != nil:
    if s.kind in symKinds:
      if result == nil: result = s
      else: return nil # ambiguous
    s = nextModuleIter(it, i.graph)

proc selectRoutine*(i: Interpreter; name: string): PSym =
  ## Selects a declared routine (proc/func/etc) from the main module.
  ## The routine needs to have the export marker ``*``. The only matching
  ## routine is returned and ``nil`` if it is overloaded.
  result = selectUniqueSymbol(i, name, {skTemplate, skMacro, skFunc,
                                        skMethod, skProc, skConverter})

proc callRoutine*(i: Interpreter; routine: PSym; args: openArray[PNode]): PNode =
  withActiveInterpreter(i):
    result = vm.execProc(PCtx i.graph.vm, routine, args)

proc getGlobalValue*(i: Interpreter; letOrVar: PSym): PNode =
  withActiveInterpreter(i):
    result = vm.getGlobalValue(PCtx i.graph.vm, letOrVar)

proc setGlobalValue*(i: Interpreter; letOrVar: PSym, val: PNode) =
  ## Sets a global value to a given PNode, does not do any type checking.
  withActiveInterpreter(i):
    vm.setGlobalValue(PCtx i.graph.vm, letOrVar, val)

proc implementRoutine*(i: Interpreter; pkg, module, name: string;
                       impl: proc (a: VmArgs) {.closure, gcsafe.}) =
  requireInterpreter(i)
  let vm = PCtx(i.graph.vm)
  vm.registerCallback(pkg & "." & module & "." & name, impl)

proc evalScript*(i: Interpreter; scriptStream: PLLStream = nil) =
  ## This can also be used to *reload* the script.
  withActiveInterpreter(i):
    assert i.mainModule != nil, "no main module selected"
    initStrTables(i.graph, i.mainModule)
    i.graph.cacheSeqs.clear()
    i.graph.cacheCounters.clear()
    i.graph.cacheTables.clear()
    i.mainModule.ast = nil

    let s = if scriptStream != nil: scriptStream
            else: i.graph.config.openSource(findFile(i.graph.config, i.scriptName))
    discard processPipelineModule(i.graph, i.mainModule, i.idgen, s)

proc findNimStdLib*(): string =
  ## Tries to find a path to a valid "system.nim" file.
  ## Returns "" on failure.
  try:
    let nimexe = os.findExe("nim")
      # this can't work with choosenim shims, refs https://github.com/dom96/choosenim/issues/189
      # it'd need `nim dump --dump.format:json . | jq -r .libpath`
      # which we should simplify as `nim dump --key:libpath`
    if nimexe.len == 0: return ""
    result = nimexe.splitPath()[0] /../ "lib"
    if not fileExists(result / "system.nim"):
      when defined(unix):
        result = nimexe.expandSymlink.splitPath()[0] /../ "lib"
        if not fileExists(result / "system.nim"): return ""
  except OSError, ValueError:
    return ""

proc findNimStdLibCompileTime*(): string =
  ## Same as `findNimStdLib` but uses source files used at compile time,
  ## and asserts on error.
  result = querySetting(libPath)
  doAssert fileExists(result / "system.nim"), "result:" & result

proc createInterpreter*(scriptName: string;
                        searchPaths: openArray[string];
                        flags: TSandboxFlags = {},
                        defines = @[("nimscript", "true")],
                        registerOps = true;
                        sourceProvider: SourceProvider = nil): Interpreter =
  ## sourceProvider supplies source storage, including the matching standard
  ## library. It does not replace interpreted program I/O or native tool output.
  var conf = newConfigRef()
  conf.sourceProvider = sourceProvider
  if sourceProvider != nil:
    if sourceProvider.exists == nil or sourceProvider.read == nil or
        sourceProvider.canonicalize == nil:
      raise newException(ValueError, "source provider requires exists, read and canonicalize")
    conf.setFromProjectName(scriptName)
  var cache = newIdentCache()
  var graph = newModuleGraph(cache, conf)
  connectPipelineCallbacks(graph)
  initDefines(conf.symbols)
  for define in defines:
    defineSymbol(conf.symbols, define[0], define[1])
  let nimScript = isDefined(conf, "nimscript")
  if nimScript:
    defineSymbol(conf.symbols, "nimconfig")

  for p in searchPaths:
    conf.searchPaths.add(AbsoluteDir p)
    if conf.libpath.isEmpty: conf.libpath = AbsoluteDir p

  var m = graph.makeModule(scriptName)
  incl(m, sfMainModule)
  var idgen = idGeneratorFromModule(m)
  var vm = newCtx(m, cache, graph, idgen)
  vm.mode = emRepl
  vm.features = flags
  if registerOps:
    vm.registerAdditionalOps() # Required to register parts of stdlib modules
    if nimScript:
      vm.registerNimScriptOps(scriptName)
  graph.vm = vm
  setPipeLinePass(graph, EvalPass)
  graph.compilePipelineSystemModule()
  result = Interpreter(mainModule: m, graph: graph, scriptName: scriptName, idgen: idgen)

proc destroyInterpreter*(i: Interpreter) =
  ## Releases the interpreter's VM storage, callbacks, and compiler graph.
  ## Nil and already destroyed interpreters are accepted. Further operations
  ## through any alias of this interpreter raise ValueError. Materialized PNode
  ## results remain ordinary host values; VM addresses and symbols must no
  ## longer be used. Interpreted global destructor hooks are not executed.
  ##
  ## Disposal during a facade operation (including its native callbacks and
  ## diagnostic hooks) raises ValueError. Callers using the lower-level PCtx
  ## APIs must separately ensure that no such operation is active.
  if i == nil or i.graph == nil:
    return
  if i.activeCalls != 0:
    raise newException(ValueError, "cannot destroy an active interpreter")
  let graph = i.graph
  let context = PCtx(graph.vm)
  # Invalidate every alias before releasing callbacks that may retain `i`.
  reset(i[])
  graph.vm = nil
  if context != nil:
    when hasFFI:
      dispose(context.ffiClosures)
    disposeMemory(context.mem)
    reset(context[])
  reset(graph[])

proc registerErrorHook*(i: Interpreter, hook:
                        proc (config: ConfigRef; info: TLineInfo; msg: string;
                              severity: Severity) {.gcsafe.}) =
  requireInterpreter(i)
  i.graph.config.structuredErrorHook = hook

proc runRepl*(r: TLLRepl;
              searchPaths: openArray[string];
              supportNimscript: bool) =
  ## deadcode but please don't remove... might be revived
  var conf = newConfigRef()
  var cache = newIdentCache()
  var graph = newModuleGraph(cache, conf)

  for p in searchPaths:
    conf.searchPaths.add(AbsoluteDir p)
    if conf.libpath.isEmpty: conf.libpath = AbsoluteDir p

  conf.cmd = cmdInteractive # see also `setCmd`
  conf.setErrorMaxHighMaybe
  initDefines(conf.symbols)
  defineSymbol(conf.symbols, "nimscript")
  if supportNimscript: defineSymbol(conf.symbols, "nimconfig")
  when hasFFI: defineSymbol(graph.config.symbols, "nimffi")
  var m = graph.makeStdinModule()
  incl(m, sfMainModule)
  var idgen = idGeneratorFromModule(m)

  if supportNimscript: graph.vm = setupVM(m, cache, "stdin", graph, idgen)
  setPipeLinePass(graph, InterpreterPass)
  graph.compilePipelineSystemModule()
  discard processPipelineModule(graph, m, idgen, llStreamOpenStdIn(r))
