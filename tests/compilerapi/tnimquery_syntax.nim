discard """
  output: "nimquery syntax passed"
  matrix: "--mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments"
"""

import std/[os, strutils]
import compiler/[nimquery, spans, pathutils, lineinfos, ast]

static:
  doAssert sizeof(TLineInfo) == 8, "TLineInfo size changed: " & $sizeof(TLineInfo)

const sampleBroken = """
import std/[strutils, tables as tbl]
import foo, bar
import baz except qux
from std/os import joinPath, splitFile
include frag_a
export foo

## Leading doc for Point
type
  Kind* = enum
    kInt, kStr

  Point* = object
    x*, y*: int
    case kind*: Kind
    of kInt:
      ival*: int
    of kStr:
      sval*: string

## Doc for fooBar
proc fooBar*(a: var int; b: sink string = "hi"): int {.inline.} = # trailing
  proc innerHelper(z: int): int =
    z + 1
  result = innerHelper(a) + b.len

proc foo_bar*(a: float): float =
  a * 2.0

proc FooBar*(x: int): int =
  x

func pureFn*(v: lent seq[int]; n: static int): int =
  v.len + n

proc callShowcase(x: seq[int]) =
  discard fooBar(x[0])
  discard x.fooBar(1)
  discard x.genericDot[:int](2)
  echo "hello", 42
  discard 1 | 2
  discard ~3
  discard cmd"printf hi"

const
  MyConst* = 123

let topLet = 1
var topVar = 2

# Intentional syntax error below so broken-file recovery is verified:
proc brokenProc(x: int =
"""

# 1. Parse broken source directly (no semantic analysis, never throws)
let virtPath = AbsoluteFile("/virtual/nonexistent_dir/sample_broken.nim")
let unit = parseSourceWithSpans(virtPath, sampleBroken)
doAssert unit.diagnostics.len > 0, "expected syntax diagnostics on broken file"
for d in unit.diagnostics:
  doAssert d.severity == qsError
  doAssert d.startByte >= 0 and d.endByte >= d.startByte
  doAssert d.line > 0

# 2. Virtual overlay parsing via QuerySession (file does NOT exist on disk)
let sess = newQuerySession(searchPaths = [])
sess.setOverlay(virtPath, sampleBroken)
let unit2 = sess.parseWithSpans(virtPath)
doAssert unit2.source == sampleBroken
doAssert unit2.diagnostics.len == unit.diagnostics.len

# 3. Outline checks: exact byte spans, verbatim signatures, fields, params, overloads
let items = outline(unit)
doAssert items.len > 0

proc findItem(xs: seq[OutlineItem]; name: string; idx = 0): OutlineItem =
  var seen = 0
  for it in xs:
    if it.name == name:
      if seen == idx: return it
      inc seen
  raise newException(ValueError, "missing outline item: " & name)

let pt = findItem(items, "Point")
doAssert pt.kind == okType
doAssert pt.exported
doAssert slice(unit.source, pt.nameSpan) == "Point"
doAssert pt.fields.len == 5, "expected 5 fields (x, y, kind, ival, sval), got " & $pt.fields.len
var sawVariant = false
for f in pt.fields:
  if f.name == "ival":
    doAssert f.discriminator == "kind"
    doAssert f.branchValues == @["kInt"]
    sawVariant = true
doAssert sawVariant

let fb1 = findItem(items, "fooBar")
doAssert fb1.kind == okProc
doAssert fb1.exported
doAssert fb1.signature == """proc fooBar*(a: var int; b: sink string = "hi"): int {.inline.}"""
doAssert slice(unit.source, fb1.nameSpan) == "fooBar"
doAssert fb1.bodySpan.len > 0'u32
doAssert fb1.pragmas == @["inline"]
doAssert fb1.params.len == 2
doAssert fb1.params[0].name == "a" and fb1.params[0].isVar
doAssert fb1.params[1].name == "b" and fb1.params[1].isSink and fb1.params[1].defaultVal == "\"hi\""
doAssert "Doc for fooBar" in fb1.docComment
doAssert slice(unit.source, fb1.expandedSpan).contains("## Doc for fooBar")
doAssert fb1.children.len == 1 and fb1.children[0].name == "innerHelper"
doAssert fb1.startLine > 0 and fb1.endLine >= fb1.startLine and fb1.indent == 0
# Exact Nim overload grouping: fooBar and foo_bar match; FooBar is distinct!
doAssert fb1.overloadCount == 2 and fb1.overloadIndex == 0
let fb2 = findItem(items, "foo_bar")
doAssert fb2.overloadCount == 2 and fb2.overloadIndex == 1
let capFb = findItem(items, "FooBar")
doAssert capFb.overloadCount == 1 and capFb.overloadIndex == 0

let pf = findItem(items, "pureFn")
doAssert pf.kind == okFunc
doAssert pf.params.len == 2
doAssert pf.params[0].isLent
doAssert pf.params[1].isStatic

# 4. Imports extraction
let imps = extractImports(unit)
var impPaths: seq[string] = @[]
var sawAlias, sawExcept, sawFrom, sawInclude, sawExport = false
for imp in imps:
  impPaths.add imp.modulePath
  if imp.modulePath == "std/tables" and imp.alias == "tbl": sawAlias = true
  if imp.kind == ikImportExcept and imp.modulePath == "baz" and imp.symbols == @["qux"]: sawExcept = true
  if imp.kind == ikFromImport and imp.modulePath == "std/os" and imp.symbols == @["joinPath", "splitFile"]: sawFrom = true
  if imp.kind == ikInclude and imp.modulePath == "frag_a": sawInclude = true
  if imp.kind == ikExport and imp.modulePath == "foo": sawExport = true
doAssert "std/strutils" in impPaths
doAssert "foo" in impPaths and "bar" in impPaths
doAssert sawAlias and sawExcept and sawFrom and sawInclude and sawExport

# 5. Syntactic calls (ordinary, UFCS, UFCS generic, command, infix, prefix, nkCallStrLit)
let calls = syntacticCalls(unit)
var sawOrd, sawUfcs, sawUfcsGen, sawCmd, sawInfix, sawPrefix, sawStrLit = false
for c in calls:
  if c.enclosingDecl == "callShowcase":
    if c.calleeName == "fooBar" and not c.isUfcs: sawOrd = true
    if c.calleeName == "fooBar" and c.isUfcs and c.receiver == "x": sawUfcs = true
    if c.calleeName == "genericDot" and c.isUfcs and c.receiver == "x": sawUfcsGen = true
    if c.calleeName == "echo" and c.isCommand and c.argCount == 2: sawCmd = true
    if c.calleeName == "|" and c.isInfix and c.argCount == 2: sawInfix = true
    if c.calleeName == "~" and c.isPrefix and c.argCount == 1: sawPrefix = true
    if c.calleeName == "cmd" and c.isCallStrLit: sawStrLit = true
doAssert sawOrd, "missing ordinary call"
doAssert sawUfcs, "missing UFCS call"
doAssert sawUfcsGen, "missing UFCS generic call"
doAssert sawCmd, "missing command call"
doAssert sawInfix, "missing infix call"
doAssert sawPrefix, "missing prefix call"
doAssert sawStrLit, "missing nkCallStrLit call"

sess.close()
echo "nimquery syntax passed"
