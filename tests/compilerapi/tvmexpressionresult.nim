discard """
  output: "VM expression result ownership passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import ../../compiler/[ast, llstream, nimeval, vm, vmdef, vmmem]
import std/[importutils, os]

privateAccess(Interpreter)

let standardLibrary = findNimStdLibCompileTime()
let interpreter = createInterpreter("expression_result.nim",
  [standardLibrary, standardLibrary / "pure", standardLibrary / "core"],
  defines = @[("noSignalHandler", "true")])
let context = PCtx(interpreter.graph.vm)
interpreter.evalScript(llStreamOpen("""
proc managed*(): string =
  result = newString(65527)
  result[0] = 'a'
  result[^1] = 'z'
proc nested*(): seq[string] = @[managed(), managed()]
"""))

proc evaluate(name: string): PNode =
  let routine = interpreter.selectRoutine(name)
  doAssert routine != nil
  let call = newTree(nkCall, newSymNode(routine))
  call.typ = routine.typ.returnType
  evalExpr(context, call)

let retained = evaluate("managed")
doAssert retained.strVal.len == 65527
doAssert retained.strVal[0] == 'a' and retained.strVal[^1] == 'z'
discard evaluate("nested")
let heapBefore = context.mem.bytesInUse
let stackBefore = context.mem.stackMark()
for attempt in 0..<8:
  doAssert evaluate("managed").strVal.len == 65527
  let nested = evaluate("nested")
  doAssert nested.len == 2
  doAssert nested[0].strVal.len == 65527
  doAssert nested[1].strVal[^1] == 'z'
  doAssert context.mem.bytesInUse == heapBefore,
    "expression result retained VM payload bytes: " &
    $(context.mem.bytesInUse - heapBefore)
  doAssert context.mem.stackMark() == stackBefore
interpreter.destroyInterpreter()
doAssert context.mem.bytesInUse == 0
doAssert retained.strVal[0] == 'a' and retained.strVal[^1] == 'z'
echo "VM expression result ownership passed"
