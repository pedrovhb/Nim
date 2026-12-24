discard """
  output: "nimquery sem passed"
  matrix: "--mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments"
"""

import std/[os, options, strutils, compilesettings]
import compiler/[nimquery, pathutils, astdef, lineinfos]

proc findLineCol(src, needle: string; occurrence = 0): tuple[line, col: int] =
  var seen = 0
  var lineNo = 1
  for line in src.splitLines():
    var start = 0
    while true:
      let pos = line.find(needle, start)
      if pos < 0: break
      if seen == occurrence:
        return (lineNo, pos)
      inc seen
      start = pos + 1
    inc lineNo
  raise newException(ValueError, "needle not found: " & needle)

let stdlib = querySetting(libPath)
let virtDir = getTempDir() / "nimquery_virt_sem"
let helperFile = AbsoluteFile(virtDir / "shelper.nim")
let mainFile = AbsoluteFile(virtDir / "smain.nim")

let helperSrc = """
import std/macros

type
  ## A 2D point
  Point* = object
    x*: int
    y*: int

  Box*[T] = object
    val*: T

  MyEffect* = object of RootEffect
  ForbiddenEffect* = object of RootEffect

proc compute*(a: int): int =
  a + 1

proc compute*(a: string): string =
  a & "!"

proc wrap*[T](v: T): Box[T] =
  Box[T](val: v)

proc mayFail*(x: int): int =
  if x < 0:
    raise newException(ValueError, "neg")
  x

func pureAdd*(a, b: int): int =
  a + b

proc taggedOp*(x: int): int {.tags: [MyEffect], forbids: [ForbiddenEffect].} =
  x + 2

proc genericRaise*[T](x: T): T =
  x

macro doubleExpr*(e: untyped): untyped =
  result = quote do:
    (`e`) + (`e`)

macro addTen*(x: untyped): untyped =
  result = quote do:
    (`x`) + 10

template `|+|`*(a, b: untyped): untyped =
  (a) + (b) * 2

template `~~`*(x: untyped): untyped =
  -(x)

template magicAnswer*(): int =
  42

template fmtLit*(s: static string): string =
  "FMT:" & s

macro doubleResult*(prc: untyped): untyped =
  result = prc
  let body = result[6]
  result[6] = quote do:
    (`body`) * 2

template innerT*(x: untyped): untyped =
  (x) + 100

template outerT*(x: untyped): untyped =
  innerT(x) * 3

"""

let mainSrc = """
import shelper

proc demo*(): int =
  let localVal = 7
  let p = Point(x: localVal, y: 3)
  let cInt1 = compute(localVal)
  let cInt2 = compute(p.x)
  let cStr = compute("hi")
  let b = wrap(42)
  let sumExpr = p.x + p.y
  let mf = mayFail(1)
  let pa = pureAdd(2, 3)
  let to = taggedOp(4)
  let gr = genericRaise(5)
  let mOrd = doubleExpr(10)
  let mUfcs = localVal.addTen()
  let mInfix = 3 |+| 4
  let mPrefix = ~~5
  let mZero = magicAnswer
  let mStr = fmtLit"hello"
  let mNested = outerT(localVal)
  result = cInt1 + cInt2 + cStr.len + b.val + sumExpr + mf + pa + to + gr +
           mOrd + mUfcs + mInfix + mPrefix + mZero + mStr.len + mNested

proc pragTarget*(): int {.doubleResult.} =
  21

{.pragma: myInline, inline.}
proc userPragTarget*(): int {.myInline.} =
  9
"""

let sess = newQuerySession(searchPaths = [virtDir], stdlibPath = stdlib)
sess.preloadStdlib(["system", "std/macros"])
sess.setOverlay(helperFile, helperSrc)
sess.setOverlay(mainFile, mainSrc)

let chk = sess.checkProject(mainFile)
doAssert chk.ok, "expected clean sem project, got errors: " & $chk.errors

# -----------------------------------------------------------------------------
# 1. defAt (local, cross-module overloads, type with doc)
# -----------------------------------------------------------------------------
let (lLocalUse, cLocalUse) = findLineCol(mainSrc, "localVal", 1)
let defLocal = sess.defAt(mainFile, mainFile, lLocalUse, cLocalUse)
doAssert defLocal.isSome
doAssert defLocal.get.name == "localVal"
doAssert defLocal.get.line == findLineCol(mainSrc, "localVal", 0).line

let (lCompIntUse, cCompIntUse) = findLineCol(mainSrc, "compute(localVal)")
let (lCompStrUse, cCompStrUse) = findLineCol(mainSrc, "compute(\"hi\")")
let defCompInt = sess.defAt(mainFile, mainFile, lCompIntUse, cCompIntUse)
let defCompStr = sess.defAt(mainFile, mainFile, lCompStrUse, cCompStrUse)
doAssert defCompInt.isSome and defCompStr.isSome
doAssert defCompInt.get.file == sess.overlay.canonicalize(helperFile)
doAssert defCompStr.get.file == sess.overlay.canonicalize(helperFile)
doAssert defCompInt.get.line != defCompStr.get.line, "overload defs must have distinct lines"
doAssert defCompInt.get.symbolId != defCompStr.get.symbolId, "overload symbolIds must differ"

let (lPointUse, cPointUse) = findLineCol(mainSrc, "Point(")
let defPoint = sess.defAt(mainFile, mainFile, lPointUse, cPointUse)
doAssert defPoint.isSome
doAssert defPoint.get.name == "Point"
doAssert defPoint.get.symKind == skType

# -----------------------------------------------------------------------------
# 2. usesAt (local + cross-module + overload separation + includeDef)
# -----------------------------------------------------------------------------
let usesLocal = sess.usesAt(mainFile, mainFile, lLocalUse, cLocalUse, includeDef = false)
doAssert usesLocal.len >= 3, "expected >=3 uses of localVal, got " & $usesLocal.len
let usesLocalInc = sess.usesAt(mainFile, mainFile, lLocalUse, cLocalUse, includeDef = true)
doAssert usesLocalInc.len == usesLocal.len + 1

let (lCompIntDef, cCompIntDef) = findLineCol(helperSrc, "compute*(a: int)")
let usesCompInt = sess.usesAt(mainFile, helperFile, lCompIntDef, cCompIntDef, includeDef = false)
doAssert usesCompInt.len == 2, "expected 2 int-overload uses, got " & $usesCompInt.len
for u in usesCompInt:
  doAssert u.line != lCompStrUse, "int overload uses must NOT include string overload call"

let (lCompStrDef, cCompStrDef) = findLineCol(helperSrc, "compute*(a: string)")
let usesCompStr = sess.usesAt(mainFile, helperFile, lCompStrDef, cCompStrDef, includeDef = false)
doAssert usesCompStr.len == 1 and usesCompStr[0].line == lCompStrUse

# -----------------------------------------------------------------------------
# 3. typeAt (symbol with object fields, unnamed expression, generic inst)
# -----------------------------------------------------------------------------
let (lPUse, cPUse) = findLineCol(mainSrc, "p.x")
let tP = sess.typeAt(mainFile, mainFile, lPUse, cPUse)
doAssert tP.isSome and tP.get.found
doAssert tP.get.displayType == "Point"
doAssert tP.get.typeKind == tyObject
doAssert tP.get.fields.len == 2
doAssert tP.get.defFile == sess.overlay.canonicalize(helperFile)

# Unnamed binary expression (`+` on `p.x + p.y`)
let (lPlus, cPlus) = findLineCol(mainSrc, "+ p.y")
let tExpr = sess.typeAt(mainFile, mainFile, lPlus, cPlus)
doAssert tExpr.isSome and tExpr.get.found
doAssert tExpr.get.typeKind == tyInt, "expected tyInt for p.x + p.y, got " & $tExpr.get.typeKind

# Generic instantiation (`b` of type `Box[int]`)
let (lBoxUse, cBoxUse) = findLineCol(mainSrc, "b.val")
let tBox = sess.typeAt(mainFile, mainFile, lBoxUse, cBoxUse)
doAssert tBox.isSome and tBox.get.found
doAssert "Box" in tBox.get.displayType and "int" in tBox.get.displayType
doAssert tBox.get.isGenericInst

# -----------------------------------------------------------------------------
# 4. effectsAt (raises, noSideEffect/gcsafe, tags/forbids, generic delayed)
# -----------------------------------------------------------------------------
let (lMf, cMf) = findLineCol(mainSrc, "mayFail(1)")
let effMf = sess.effectsAt(mainFile, mainFile, lMf, cMf)
doAssert effMf.isSome and effMf.get.found
doAssert effMf.get.raisesKnown
doAssert "ValueError" in effMf.get.raises, "expected ValueError in raises: " & $effMf.get.raises

let (lPa, cPa) = findLineCol(mainSrc, "pureAdd(2, 3)")
let effPa = sess.effectsAt(mainFile, mainFile, lPa, cPa)
doAssert effPa.isSome and effPa.get.found
doAssert effPa.get.raisesKnown and effPa.get.raises.len == 0
doAssert effPa.get.isNoSideEffect and effPa.get.isGcSafe

let (lTo, cTo) = findLineCol(mainSrc, "taggedOp(4)")
let effTo = sess.effectsAt(mainFile, mainFile, lTo, cTo)
doAssert effTo.isSome and effTo.get.found
doAssert effTo.get.tagsKnown and "MyEffect" in effTo.get.tags, "got effTo=" & $effTo.get
doAssert "ForbiddenEffect" in effTo.get.forbids

let (lGrDef, cGrDef) = findLineCol(helperSrc, "genericRaise*[T]")
let effGrDef = sess.effectsAt(mainFile, helperFile, lGrDef, cGrDef)
doAssert effGrDef.isSome and effGrDef.get.found
doAssert effGrDef.get.effectsDelayed

# -----------------------------------------------------------------------------
# 5. expandMacroAt (all surface syntax forms + 1-level vs full expansion)
# -----------------------------------------------------------------------------
# 5a. Ordinary macro call
let (lOrd, cOrd) = findLineCol(mainSrc, "doubleExpr(10)")
let exOrd = sess.expandMacroAt(mainFile, mainFile, lOrd, cOrd, levels = 1)
doAssert exOrd.isSome and exOrd.get.found
doAssert exOrd.get.callee == "doubleExpr"
doAssert exOrd.get.symKind == "macro"
doAssert "10" in exOrd.get.expandedCode and "+" in exOrd.get.expandedCode

# 5b. UFCS dot-macro (`localVal.addTen()`)
let (lUfcs, cUfcs) = findLineCol(mainSrc, "addTen()")
let exUfcs = sess.expandMacroAt(mainFile, mainFile, lUfcs, cUfcs, levels = 1)
doAssert exUfcs.isSome and exUfcs.get.found
doAssert exUfcs.get.callee == "addTen"
doAssert "10" in exUfcs.get.expandedCode

# 5c. Infix template (`3 |+| 4`)
let (lInfix, cInfix) = findLineCol(mainSrc, "|+|")
let exInfix = sess.expandMacroAt(mainFile, mainFile, lInfix, cInfix, levels = 1)
doAssert exInfix.isSome and exInfix.get.found
doAssert exInfix.get.callee == "|+|"
doAssert exInfix.get.symKind == "template"
doAssert "*" in exInfix.get.expandedCode

# 5d. Prefix template (`~~5`)
let (lPref, cPref) = findLineCol(mainSrc, "~~5")
let exPref = sess.expandMacroAt(mainFile, mainFile, lPref, cPref, levels = 1)
doAssert exPref.isSome and exPref.get.found
doAssert exPref.get.callee == "~~"
doAssert "-" in exPref.get.expandedCode

# 5e. Zero-arg nkIdent template (`magicAnswer`)
let (lZero, cZero) = findLineCol(mainSrc, "magicAnswer")
let exZero = sess.expandMacroAt(mainFile, mainFile, lZero, cZero, levels = 1)
doAssert exZero.isSome and exZero.get.found
doAssert exZero.get.callee == "magicAnswer"
doAssert "42" in exZero.get.expandedCode

# 5f. Generalized string literal (`fmtLit"hello"`)
let (lStr, cStr) = findLineCol(mainSrc, "fmtLit\"hello\"")
let exStr = sess.expandMacroAt(mainFile, mainFile, lStr, cStr, levels = 1)
doAssert exStr.isSome and exStr.get.found
doAssert exStr.get.callee == "fmtLit"
doAssert "FMT:" in exStr.get.expandedCode

# 5g. Custom routine macro pragma (`{.doubleResult.}`)
let (lPrag, cPrag) = findLineCol(mainSrc, "doubleResult")
let exPrag = sess.expandMacroAt(mainFile, mainFile, lPrag, cPrag, levels = 1)
doAssert exPrag.isSome and exPrag.get.found
doAssert exPrag.get.callee == "doubleResult"
doAssert "2" in exPrag.get.expandedCode

# 5h. User pragma (`{.myInline.}`)
let (lUPrag, cUPrag) = findLineCol(mainSrc, "myInline", 1)
let exUPrag = sess.expandMacroAt(mainFile, mainFile, lUPrag, cUPrag, levels = 1)
doAssert exUPrag.isSome and exUPrag.get.found
doAssert exUPrag.get.callee == "myInline"
doAssert exUPrag.get.symKind == "pragma"
doAssert "inline" in exUPrag.get.expandedCode

# 5i. 1-level vs full expansion on nested `outerT(7)` -> `innerT(7) * 3` -> `(7 + 100) * 3`
let (lNest, cNest) = findLineCol(mainSrc, "outerT(localVal)")
let ex1 = sess.expandMacroAt(mainFile, mainFile, lNest, cNest, levels = 1)
doAssert ex1.isSome and ex1.get.found
doAssert "innerT" in ex1.get.expandedCode, "1-level expansion should keep innerT: " & ex1.get.expandedCode

let exFull = sess.expandMacroAt(mainFile, mainFile, lNest, cNest, levels = 0)
doAssert exFull.isSome and exFull.get.found
doAssert "100" in exFull.get.expandedCode, "full expansion should expand innerT: " & exFull.get.expandedCode
doAssert exFull.get.steps.len >= 2, "expected >=2 expansion steps, got " & $exFull.get.steps.len

# 5j. Warm graph integrity after all macro expansions
let chkAfter = sess.checkProject(mainFile)
doAssert chkAfter.ok
let defAfter = sess.defAt(mainFile, mainFile, lCompIntUse, cCompIntUse)
doAssert defAfter.isSome and defAfter.get.name == "compute"

sess.close()
echo "nimquery sem passed"
