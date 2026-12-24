discard """
  action: "run"
"""

import std/strutils
import compiler/[ast, idents, lineinfos, options, parser, sourcesplice, spans, tokenkinds]

proc findFirst(n: PNode; kind: TNodeKind): PNode =
  if n == nil: return nil
  if n.kind == kind: return n
  for i in 0 ..< n.safeLen:
    let r = findFirst(n[i], kind)
    if r != nil: return r
  nil

proc findAll(n: PNode; kind: TNodeKind; outNodes: var seq[PNode]) =
  if n == nil: return
  if n.kind == kind:
    outNodes.add(n)
  for i in 0 ..< n.safeLen:
    findAll(n[i], kind, outNodes)

proc testLineInfoSize() =
  when not defined(nimpretty):
    doAssert sizeof(TLineInfo) == 8, "Expected sizeof(TLineInfo) == 8, got " & $sizeof(TLineInfo)

proc testLosslessReconstruct() =
  let cache = newIdentCache()
  let conf = newConfigRef()
  conf.m.errorOutputs = {}

  # Complex source exercising: UTF-8 BOM, CRLF, nested #[ #[ ]# ]#, ## & ##[...]##,
  # """...""" at col 0, r"...", cmd"...", *:, unicode operators, trailing comments,
  # semicolon-separated statements, indented blocks, trailing whitespace/comments at EOF.
  let complexSrc =
    "\xEF\xBB\xBF" &
    "# leading non-doc comment\r\n" &
    "#[ outer #[ nested ]# block comment ]#\r\n" &
    "##[ Multi-line\r\n" &
    "    doc block comment ]##\r\n" &
    "import std/strutils # trailing import comment\r\n" &
    "\r\n" &
    "type\r\n" &
    "  Foo* = object ## type doc\r\n" &
    "    field*: int # field comment\r\n" &
    "\r\n" &
    "## Doc line 1\r\n" &
    "## Doc line 2\r\n" &
    "proc demo*(x: int): string =\r\n" &
    "  let a = r\"raw\"\"str\"\r\n" &
    "  let b = cmd\"gen\"\r\n" &
    "  let c = \"\"\"\r\n" &
    "col0 line\r\n" &
    "  indented line\r\n" &
    "\"\"\"\r\n" &
    "  let u = x × 2 ± 1\r\n" &
    "  let p = 1; let q = 2 # semicolon line\r\n" &
    "  result = a & b & c & $u & $p & $q\r\n" &
    "\r\n" &
    "# trailing eof comment\r\n"

  let (ast, idx) = parseStringWithSpans(complexSrc, cache, conf, "complex_spans.nim")
  doAssert ast.kind == nkStmtList
  doAssert idx.sourceLen == uint32(complexSrc.len)
  let rebuilt = reconstruct(idx, complexSrc)
  doAssert rebuilt == complexSrc,
    "Lossless round-trip failed!\nExpected len=" & $complexSrc.len &
    " got len=" & $rebuilt.len

  # Check UTF-8 BOM recorded as trBom
  doAssert idx.trivia.len > 0 and idx.trivia[0].kind == trBom
  doAssert slice(complexSrc, idx.trivia[0].span) == "\xEF\xBB\xBF"

  # Check byteToLineCol / lineColToByte round-trip for every token
  for i in 0 ..< idx.tokens.len:
    let t = idx.tokens[i]
    if t.tokType == tkEof: continue
    let (ln, col) = idx.byteToLineCol(t.span.off)
    doAssert ln == int(t.line), "line mismatch for token " & $i & ": " & $ln & " vs " & $t.line
    doAssert idx.lineColToByte(ln, col) == t.span.off
    let found = idx.tokenAtByte(t.span.off)
    doAssert found == TokenId(uint32(i + 1))
    doAssert idx.tokenAtLineCol(ln, col) == found

  # Empty and comment-only files also round-trip losslessly
  for edge in ["", "   \n", "# only comment\n", "## only doc\n", "## doc no nl"]:
    let (_, eIdx) = parseStringWithSpans(edge, cache, conf, "edge.nim")
    doAssert reconstruct(eIdx, edge) == edge

proc testExactNodeSpans() =
  let cache = newIdentCache()
  let conf = newConfigRef()
  conf.m.errorOutputs = {}

  let src = """import std/[strutils, sequtils]

type
  Point* = object
    x*, y*: int
  Box[T] = ref object
    val: T

## Computes a transformed value.
## Handles UFCS and case dispatch.
proc compute*(x: int; y: int): int =
  let a = x.mapIt[:int](y)
  let b = a + y * 2
  case b
  of 0:
    result = 1
  else:
    result = b # final comment
"""
  let (ast, idx) = parseStringWithSpans(src, cache, conf, "exact_nodes.nim")
  doAssert reconstruct(idx, src) == src

  # 1. nkImportStmt
  let imp = findFirst(ast, nkImportStmt)
  doAssert imp != nil
  doAssert slice(src, idx.spanOf(imp)) == "import std/[strutils, sequtils]"

  # 2. nkTypeSection (MUST start at `type` keyword!)
  let typeSec = findFirst(ast, nkTypeSection)
  doAssert typeSec != nil
  let expectedTypeSec =
    "type\n  Point* = object\n    x*, y*: int\n  Box[T] = ref object\n    val: T"
  doAssert slice(src, idx.spanOf(typeSec)) == expectedTypeSec,
    "Got nkTypeSection: " & repr(slice(src, idx.spanOf(typeSec)))

  # 3. nkTypeDef (even though parser overwrites result.info with `=`)
  var typeDefs: seq[PNode]
  findAll(typeSec, nkTypeDef, typeDefs)
  doAssert typeDefs.len == 2
  doAssert slice(src, idx.spanOf(typeDefs[0])) == "Point* = object\n    x*, y*: int"
  doAssert slice(src, idx.spanOf(typeDefs[1])) == "Box[T] = ref object\n    val: T"

  # 4. nkPostfix (`Point*`, `x*`, `compute*`)
  let pointName = typeDefs[0][0]
  doAssert pointName.kind == nkPostfix
  doAssert slice(src, idx.spanOf(pointName)) == "Point*"

  # 5. nkProcDef (full, name, params, body, expandedDeclSpan)
  let procNode = findFirst(ast, nkProcDef)
  doAssert procNode != nil
  let expectedProc =
    "proc compute*(x: int; y: int): int =\n" &
    "  let a = x.mapIt[:int](y)\n" &
    "  let b = a + y * 2\n" &
    "  case b\n" &
    "  of 0:\n" &
    "    result = 1\n" &
    "  else:\n" &
    "    result = b"
  doAssert slice(src, idx.spanOf(procNode)) == expectedProc,
    "Got nkProcDef: " & repr(slice(src, idx.spanOf(procNode)))
  doAssert slice(src, idx.spanOf(procNode[0])) == "compute*"
  doAssert slice(src, idx.spanOf(procNode[3])) == "(x: int; y: int): int"
  let procBody = procNode[6]
  doAssert slice(src, idx.spanOf(procBody)) ==
    "let a = x.mapIt[:int](y)\n" &
    "  let b = a + y * 2\n" &
    "  case b\n" &
    "  of 0:\n" &
    "    result = 1\n" &
    "  else:\n" &
    "    result = b"

  # expandedDeclSpan with leading doc comments + trailing line comment
  let expSpan = idx.expandedDeclSpan(procNode,
    includeLeadingDocs = true,
    includeTrailingLineComment = true,
    includeTrailingNewline = false)
  let expectedExpanded =
    "## Computes a transformed value.\n" &
    "## Handles UFCS and case dispatch.\n" &
    expectedProc & " # final comment"
  doAssert slice(src, expSpan) == expectedExpanded,
    "Got expandedDeclSpan: " & repr(slice(src, expSpan))

  # expandedDeclSpan with trailing newline
  let expSpanNl = idx.expandedDeclSpan(procNode,
    includeLeadingDocs = true,
    includeTrailingLineComment = true,
    includeTrailingNewline = true)
  doAssert slice(src, expSpanNl) == expectedExpanded & "\n"

  # 6. UFCS dotExpr `x.mapIt[:int](y)` -> nkCall(nkBracketExpr(mapIt, int), x, y)
  let ufcsCall = findFirst(procBody, nkCall)
  doAssert ufcsCall != nil
  doAssert slice(src, idx.spanOf(ufcsCall)) == "x.mapIt[:int](y)",
    "Got UFCS nkCall: " & repr(slice(src, idx.spanOf(ufcsCall)))
  doAssert ufcsCall[0].kind == nkBracketExpr
  doAssert slice(src, idx.spanOf(ufcsCall[0])) == "mapIt[:int]"

  # 7. nkInfix (`a + y * 2` and `y * 2`)
  var infixes: seq[PNode]
  findAll(procBody, nkInfix, infixes)
  doAssert infixes.len == 2
  doAssert slice(src, idx.spanOf(infixes[0])) == "a + y * 2"
  doAssert slice(src, idx.spanOf(infixes[1])) == "y * 2"

  # 8. nkCaseStmt
  let caseNode = findFirst(procBody, nkCaseStmt)
  doAssert caseNode != nil
  doAssert slice(src, idx.spanOf(caseNode)) ==
    "case b\n  of 0:\n    result = 1\n  else:\n    result = b"

proc testTriviaAndExtraConstructs() =
  # Affine SpanBuilder must reject copy at compile time
  doAssert not compiles((
    var a = initSpanBuilder(FileIndex(0), 0'u32);
    var b = a;
    a.recordLineStart(1'u32);
    discard b
  ))

  let cache = newIdentCache()
  let conf = newConfigRef()
  conf.m.errorOutputs = {}

  let src = """let tagged* {.used.} = 42 # inline note
template wrap(body: untyped) = body
wrap:
  discard
"""
  let (ast, idx) = parseStringWithSpans(src, cache, conf, "extra_spans.nim")
  doAssert reconstruct(idx, src) == src

  # identWithPragma (`tagged* {.used.}`) and nkPragma (`{.used.}`)
  let pragmaExpr = findFirst(ast, nkPragmaExpr)
  doAssert pragmaExpr != nil
  doAssert slice(src, idx.spanOf(pragmaExpr)) == "tagged* {.used.}"
  let pragmaNode = findFirst(pragmaExpr, nkPragma)
  doAssert pragmaNode != nil
  doAssert slice(src, idx.spanOf(pragmaNode)) == "{.used.}"

  # Trailing trivia on `42` includes `# inline note` and `\n`
  let letSec = ast[0]
  doAssert letSec.kind == nkLetSection
  let (_, lastTok) = idx.nodeTokRange(letSec)
  doAssert lastTok.isValid
  doAssert slice(src, idx.token(lastTok).span) == "42"
  let trail = idx.trailingTrivia(lastTok)
  doAssert trail.len >= 2
  var sawComment = false
  var sawNl = false
  for tr in trail:
    if tr.kind == trLineComment and slice(src, tr.span) == "# inline note":
      sawComment = true
    if tr.kind == trNewline:
      sawNl = true
  doAssert sawComment and sawNl

  # Leading trivia on `template` is empty because `\n` attached to `42`'s trailingTrivia
  let tmplNode = ast[1]
  doAssert tmplNode.kind == nkTemplateDef
  let (tmplFirst, _) = idx.nodeTokRange(tmplNode)
  doAssert idx.leadingTrivia(tmplFirst).len == 0

  # postExprBlocks (`wrap:\n  discard`)
  let callNode = ast[2]
  doAssert callNode.kind == nkCall
  doAssert slice(src, idx.spanOf(callNode)) == "wrap:\n  discard"

testLineInfoSize()
testLosslessReconstruct()
testExactNodeSpans()

proc testSourceSpliceAndReparse() =
  let cache = newIdentCache()
  let conf = newConfigRef()
  conf.m.errorOutputs = {}

  let src = """type
  OldName* = object
    x*: int

## Old doc
proc compute*(a: int): int =
  let v = a + 1
  result = v # keep comment
"""
  let (ast, idx) = parseStringWithSpans(src, cache, conf, "splice_target.nim")
  doAssert reconstruct(idx, src) == src

  # Locate exact spans for multi-hunk surgical edit:
  # 1. Rename `OldName*` -> `NewName*`
  # 2. Replace `a + 1` -> `a * 2 + 3`
  # 3. Insert a new helper proc after `compute` (zero-length insertion at end)
  let typeDef = findFirst(ast, nkTypeDef)
  doAssert typeDef != nil
  let nameSpan = idx.spanOf(typeDef[0])
  doAssert slice(src, nameSpan) == "OldName*"

  let procNode = findFirst(ast, nkProcDef)
  doAssert procNode != nil
  let infixNode = findFirst(procNode, nkInfix)
  doAssert infixNode != nil
  let infixSpan = idx.spanOf(infixNode)
  doAssert slice(src, infixSpan) == "a + 1"

  let endPos = uint32(src.len)
  let helperSnippet = "\nproc doubleIt*(n: int): int =\n  n * 2\n"

  # Supply edits out-of-order to verify deterministic sorting & O(N) splice
  let edits = @[
    TextEdit(span: ByteSpan(off: endPos, len: 0'u32), replacement: helperSnippet),
    TextEdit(span: infixSpan, replacement: "a * 2 + 3"),
    TextEdit(span: nameSpan, replacement: "NewName*")
  ]
  validateEdits(src, edits)
  let spliced = applyEdits(src, edits)

  let expectedSpliced = """type
  NewName* = object
    x*: int

## Old doc
proc compute*(a: int): int =
  let v = a * 2 + 3
  result = v # keep comment

proc doubleIt*(n: int): int =
  n * 2
"""
  doAssert spliced == expectedSpliced, "Unexpected splice output:\n" & spliced

  # Re-parse the spliced output and verify lossless spans + new AST nodes
  let (ast2, idx2) = parseStringWithSpans(spliced, cache, conf, "splice_target.nim")
  doAssert reconstruct(idx2, spliced) == spliced
  var procs: seq[PNode]
  findAll(ast2, nkProcDef, procs)
  doAssert procs.len == 2
  doAssert slice(spliced, idx2.spanOf(procs[1][0])) == "doubleIt*"
  let newTypeDef = findFirst(ast2, nkTypeDef)
  doAssert slice(spliced, idx2.spanOf(newTypeDef[0])) == "NewName*"
  let newInfix = findFirst(procs[0], nkInfix)
  doAssert slice(spliced, idx2.spanOf(newInfix)) == "a * 2 + 3"

  # Adjacent zero-length insertions at same offset preserve input order
  let ins = applyEdits("ab", @[
    TextEdit(span: ByteSpan(off: 1'u32, len: 0'u32), replacement: "X"),
    TextEdit(span: ByteSpan(off: 1'u32, len: 0'u32), replacement: "Y")
  ])
  doAssert ins == "aXYb"

  # Overlap rejection raises SpliceError
  var caughtOverlap = false
  try:
    discard applyEdits("abcdef", @[
      TextEdit(span: ByteSpan(off: 1'u32, len: 3'u32), replacement: "X"),
      TextEdit(span: ByteSpan(off: 3'u32, len: 2'u32), replacement: "Y")
    ])
  except SpliceError:
    caughtOverlap = true
  doAssert caughtOverlap, "Expected SpliceError on overlapping edits"

  # Out-of-bounds rejection raises SpliceError
  var caughtOob = false
  try:
    validateEdits(5, @[
      TextEdit(span: ByteSpan(off: 4'u32, len: 2'u32), replacement: "Z")
    ])
  except SpliceError:
    caughtOob = true
  doAssert caughtOob, "Expected SpliceError on out-of-bounds edit"

  # indentBlock preserves triple-quoted string interiors and blank lines
  let rawSnippet =
    "  if ok:\n" &
    "    let s = \"\"\"\n" &
    "col0 stays col0\n" &
    "  col2 stays col2\n" &
    "\"\"\"\n" &
    "\n" &
    "    echo s\n"
  let indented = indentBlock(rawSnippet, 4)
  let expectedIndented =
    "    if ok:\n" &
    "      let s = \"\"\"\n" &
    "col0 stays col0\n" &
    "  col2 stays col2\n" &
    "\"\"\"\n" &
    "\n" &
    "      echo s\n"
  doAssert indented == expectedIndented, "indentBlock mismatch:\n" & repr(indented)

  # unifiedDiff produces standard hunks with exact counts
  let (diffStr, hunks, added, removed) = unifiedDiff("splice_target.nim", src, spliced, contextLines = 1)
  doAssert hunks == 2, "Expected 2 hunks (adjacent edits merge within 2*contextLines), got " & $hunks & "\n" & diffStr
  let (_, hunks0, added0, removed0) = unifiedDiff("splice_target.nim", src, spliced, contextLines = 0)
  doAssert hunks0 == 3 and added0 == 5 and removed0 == 2
  doAssert removed == 2, "Expected 2 removed lines, got " & $removed
  doAssert added == 5, "Expected 5 added lines, got " & $added
  doAssert "--- a/splice_target.nim\n+++ b/splice_target.nim\n" in diffStr
  doAssert "-  OldName* = object\n+  NewName* = object\n" in diffStr
  doAssert "-  let v = a + 1\n+  let v = a * 2 + 3\n" in diffStr
  doAssert "+proc doubleIt*(n: int): int =\n" in diffStr

  # Identical input yields empty diff
  let (emptyDiff, h0, a0, r0) = unifiedDiff("same.nim", src, src)
  doAssert emptyDiff == "" and h0 == 0 and a0 == 0 and r0 == 0

testTriviaAndExtraConstructs()
testSourceSpliceAndReparse()
echo "parser spans passed"
