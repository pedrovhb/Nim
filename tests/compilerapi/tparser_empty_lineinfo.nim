discard """
  output: "parser empty node lineinfo passed"
  joinable: false
"""

import ../../compiler/[ast, idents, lineinfos, options, parser]

proc assertAllEmptyUnknown(n: PNode) =
  if n == nil: return
  if n.kind == nkEmpty:
    doAssert n.info == unknownLineInfo,
      "nkEmpty node leaked lookahead lineInfo: line=" & $n.info.line & " col=" & $n.info.col
  for i in 0 ..< n.safeLen:
    assertAllEmptyUnknown(n[i])

let src = """
var x = 1
var y: int
let a, b = 2
proc foo(p: int, q = 3, r: string): int =
  var z = p + q
  result = z
type
  Obj = object
    f1: int
    f2: string
  Tup = tuple[k: int, v: string]
"""

let conf = newConfigRef()
let cache = newIdentCache()
let tree = parseString(src, cache, conf, "empty_lineinfo_test.nim")
doAssert tree != nil and tree.kind == nkStmtList

var identDefsCount = 0
proc checkIdentDefs(n: PNode) =
  if n == nil: return
  if n.kind == nkIdentDefs:
    inc identDefsCount
    doAssert n.len >= 3
    # Type slot and default-value slot: whenever nkEmpty, info must be unknownLineInfo
    let typSlot = n[^2]
    let defSlot = n[^1]
    if typSlot.kind == nkEmpty:
      doAssert typSlot.info == unknownLineInfo,
        "nkIdentDefs empty type slot leaked info: line=" & $typSlot.info.line & " col=" & $typSlot.info.col
    if defSlot.kind == nkEmpty:
      doAssert defSlot.info == unknownLineInfo,
        "nkIdentDefs empty default slot leaked info: line=" & $defSlot.info.line & " col=" & $defSlot.info.col
  for i in 0 ..< n.safeLen:
    checkIdentDefs(n[i])

checkIdentDefs(tree)
assertAllEmptyUnknown(tree)
doAssert identDefsCount >= 7, "expected at least 7 nkIdentDefs nodes, got " & $identDefsCount

echo "parser empty node lineinfo passed"
