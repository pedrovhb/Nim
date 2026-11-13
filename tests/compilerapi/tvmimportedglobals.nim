discard """
  output: "imported global controls passed"
  joinable: false
"""

## The ordinary test needs no libffi. Building with -d:nimHasLibFFI additionally
## checks that an unprimed imported global aliases the native variable.
import "../../compiler" / [ast, condsyms, idents, lineinfos, llstream,
  modulegraphs, modules, nimeval, options, pathutils, pipelines, vm, vmdef]
import std/[os, strutils]

when defined(linux) or defined(bsd):
  {.passL: "-Wl,--export-dynamic".}

type ScriptError = object of CatchableError

var nativeShared {.exportc: "nim_vm_test_shared", dynlib.}: cint = 17

proc diagnostic(config: ConfigRef; info: TLineInfo; message: string;
                severity: Severity) {.gcsafe.} =
  if severity == Error and config.errorCounter >= config.errorMax:
    raise newException(ScriptError, message)

proc evaluate(source: string; enableFfi = false): string =
  let standardLibrary = findNimStdLibCompileTime()
  let config = newConfigRef()
  config.structuredErrorHook = diagnostic
  config.verbosity = 0
  initDefines(config.symbols)
  defineSymbol(config.symbols, "nimscript")
  if enableFfi:
    config.features.incl compiletimeFFI
  config.libpath = AbsoluteDir(standardLibrary)
  for directory in [standardLibrary, standardLibrary / "pure",
                    standardLibrary / "core"]:
    config.searchPaths.add AbsoluteDir(directory)
  let identifiers = newIdentCache()
  let graph = newModuleGraph(identifiers, config)
  graph.connectPipelineCallbacks()
  let main = graph.makeModule(currentSourcePath().parentDir / "imported_globals.nim")
  main.incl sfMainModule
  let idgen = idGeneratorFromModule(main)
  let context = newCtx(main, identifiers, graph, idgen)
  context.mode = emRepl
  context.registerAdditionalOps()
  graph.vm = context
  graph.setPipeLinePass(EvalPass)
  graph.compilePipelineSystemModule()
  try:
    discard processPipelineModule(graph, main, idgen, llStreamOpen(source))
  except ScriptError as error:
    result = error.msg

doAssert evaluate("""
var unused {.importc: "nim_vm_test_nonexistent".}: cint
var ordinary = 7
ordinary += 5
doAssert ordinary == 12
""").len == 0

let disabled = evaluate("""
var shared {.importc: "nim_vm_test_shared".}: cint
discard shared + 1
""")
doAssert "cannot 'importc' variable at compile time" in disabled, disabled

when hasFFI:
  doAssert evaluate("""
var shared {.importc: "nim_vm_test_shared".}: cint
doAssert shared == 17
shared += 25
doAssert shared == 42
""", enableFfi = true).len == 0
  doAssert nativeShared == 42
  nativeShared = 17
  doAssert evaluate("""
var shared {.importc: "nim_vm_test_shared".}: cint
static: doAssert shared == 17
shared += 25
doAssert shared == 42
""", enableFfi = true).len == 0
  doAssert nativeShared == 42

echo "imported global controls passed"
