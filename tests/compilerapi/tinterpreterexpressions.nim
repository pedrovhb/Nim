discard """
  output: "interpreter semantic expressions passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import ../../compiler/[ast, nimeval, parser, pipelines, sem,
  vm, vmdef, vmmem]
import std/[importutils, os, tables]

privateAccess(Interpreter)

let standardLibrary = findNimStdLibCompileTime()
let interpreter = createInterpreter("semantic_expressions.nim",
  [standardLibrary, standardLibrary / "pure", standardLibrary / "core"],
  defines = @[("noSignalHandler", "true")])
let graph = interpreter.graph
let context = PCtx(graph.vm)
let semantic = preparePContext(graph, interpreter.mainModule, interpreter.idgen)

proc evaluate(source: string): PNode =
  let parsed = parseString(source, graph.cache, graph.config,
    "semantic_expression.nim")
  doAssert parsed.len == 1
  let checked = semExprWithPContext(semantic, parsed[0])
  setupGlobalCtx(interpreter.mainModule, graph, interpreter.idgen)
  result = evalExpr(context, checked)

proc symbolCount(): int =
  # Include private declarations, not just the exported interface.
  semantic.topLevelScope.symbols.counter

let source = """
var total = 10
proc add(x: int): int =
  total += x
  total
proc add(): int =
  inc total
  total
proc identity[T](x: T): T = x
proc defaults(a: int; b = 7): int = a * 10 + b
type Count = distinct int
converter toCount(x: int): Count = Count(x)
proc converted(x: Count): int = int(x) + 1
proc summed(xs: varargs[int]): int =
  for x in xs: result += x
proc touch() = inc total
proc managed(): string =
  result = newString(65527)
  result[0] = 'a'
  result[^1] = 'z'
proc items(): seq[string] = @["one", "two"]
proc counted(n: int): int =
  for i in 0..<n: result += i
"""
let parsed = parseString(source, graph.cache, graph.config,
  "semantic_expressions.nim")
prePass(semantic, parsed)
let checked = semWithPContext(semantic, parsed)
setupGlobalCtx(interpreter.mainModule, graph, interpreter.idgen)
discard interpreterCode(context, checked)

doAssert evaluate("add(55)").intVal == 65
doAssert evaluate("add()").intVal == 66
doAssert evaluate("identity(23)").intVal == 23
doAssert evaluate("identity(\"generic\")").strVal == "generic"
doAssert evaluate("defaults(3)").intVal == 37
doAssert evaluate("defaults(b = 2, a = 4)").intVal == 42
doAssert evaluate("converted(8)").intVal == 9
doAssert evaluate("summed(1, 2, 3, 4)").intVal == 10
doAssert evaluate("touch()").kind == nkEmpty
doAssert evaluate("total").intVal == 67
let retained = evaluate("managed()")
doAssert retained.strVal.len == 65527
doAssert retained.strVal[0] == 'a' and retained.strVal[^1] == 'z'
let sequence = evaluate("items()")
doAssert sequence.len == 2
doAssert sequence[0].strVal == "one" and sequence[1].strVal == "two"

# Warm up generated procedures and constants before measuring repeated calls.
# Expressions may append bytecode, but must not add permanent result globals
# or wrapper declarations, nor retain their managed VM return values.
let globalsBefore = context.globalAddrs.len
let symbolsBefore = symbolCount()
let heapBefore = context.mem.bytesInUse
let stackBefore = context.mem.stackMark()
for attempt in 0..<32:
  doAssert evaluate("managed()").strVal.len == 65527
  doAssert evaluate("add(0)").intVal == 67
  doAssert context.globalAddrs.len == globalsBefore
  doAssert symbolCount() == symbolsBefore
  doAssert context.mem.bytesInUse == heapBefore
  doAssert context.mem.stackMark() == stackBefore

context.config.maxLoopIterationsVM = 100
for attempt in 0..<4:
  # Each expression gets a fresh execution budget; accumulated calls exceed it.
  doAssert evaluate("counted(50)").intVal == 1225

interpreter.destroyInterpreter()
doAssert context.mem.bytesInUse == 0
doAssert retained.strVal.len == 65527
doAssert retained.strVal[0] == 'a' and retained.strVal[^1] == 'z'
echo "interpreter semantic expressions passed"
