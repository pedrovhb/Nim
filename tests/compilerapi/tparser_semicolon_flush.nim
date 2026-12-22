discard """
  output: "parser semicolon flush passed"
"""

import ../../compiler/[ast, idents, lexer, llstream, options, parser, pathutils]

type
  CountingStream = ref object of TLLStream
    payload: string
    pos: int
    barrier: int
    crossedBarrier: bool

proc countingRead(s: PLLStream; buf: pointer; bufLen: int): int =
  let cs = CountingStream(s)
  if cs.pos >= cs.payload.len:
    return 0
  # Deliver up to the barrier first, then detect any pull past the flush ';'
  if cs.pos < cs.barrier:
    let avail = min(bufLen, cs.barrier - cs.pos)
    copyMem(buf, unsafeAddr cs.payload[cs.pos], avail)
    cs.pos += avail
    return avail
  else:
    cs.crossedBarrier = true
    let avail = min(bufLen, cs.payload.len - cs.pos)
    copyMem(buf, unsafeAddr cs.payload[cs.pos], avail)
    cs.pos += avail
    return avail

proc newCountingStream(firstChunk, remainder: string): CountingStream =
  result = CountingStream(
    kind: llsStdIn,
    repl: countingRead,
    payload: firstChunk & remainder,
    pos: 0,
    barrier: firstChunk.len,
    crossedBarrier: false
  )

proc checkFlush(chunk: string; expectedKind: TNodeKind; remainder = "\necho 999\n;") =
  let cache = newIdentCache()
  let conf = newConfigRef()
  let stream = newCountingStream(chunk, remainder)
  var p: Parser
  openParser(p, AbsoluteFile"flush_test.nim", stream, cache, conf)
  let n = parseTopLevelStmt(p)
  doAssert conf.errorCounter == 0, "unexpected parse error for: " & chunk
  doAssert n.kind == expectedKind, "expected " & $expectedKind & " got " & $n.kind & " for: " & chunk
  doAssert p.tok.tokType == tkSemiColon, "expected parser parked on tkSemiColon, got " & $p.tok.tokType & " for: " & chunk
  doAssert not stream.crossedBarrier, "parser read past flush ';' for: " & chunk
  closeParser(p)

# Indented block + column-0 ';'
checkFlush("if true:\n  echo 1\n;", nkIfStmt)

# Nested indented blocks + column-0 ';'
checkFlush("if true:\n  if false:\n    echo 1\n;", nkIfStmt)

# Column-0 ';' must prevent a subsequent 'else:' from attaching to the 'if'
block elseNotAttached:
  let cache = newIdentCache()
  let conf = newConfigRef()
  let stream = newCountingStream("if true:\n  echo 1\n;", "\nelse:\n  echo 2\n")
  var p: Parser
  openParser(p, AbsoluteFile"else_barrier.nim", stream, cache, conf)
  let n = parseTopLevelStmt(p)
  doAssert conf.errorCounter == 0
  doAssert n.kind == nkIfStmt
  doAssert n.len == 1, "expected only 1 branch (no else attached), got " & $n.len
  doAssert p.tok.tokType == tkSemiColon
  doAssert not stream.crossedBarrier
  closeParser(p)

# Single-line suite + column-0 ';'
checkFlush("if true: echo 1\n;", nkIfStmt)
checkFlush("if true: discard; echo 1\n;", nkIfStmt)

# Routines, case, try, sections, macro postExprBlocks, enums, simple statements
checkFlush("proc f() =\n  echo 1\n;", nkProcDef)
checkFlush("case x:\nof 1:\n  echo 1\n;", nkCaseStmt)
checkFlush("try:\n  a()\nexcept:\n  b()\n;", nkTryStmt)
checkFlush("var\n  x = 1\n;", nkVarSection)
checkFlush("type\n  Foo = object\n    x: int\n;", nkTypeSection)
checkFlush("type E = enum a, b;", nkTypeSection)
checkFlush("myMacro:\n  a -> b\n;", nkCall)
checkFlush("echo 1;", nkCommand)
checkFlush("foo()\n;", nkCall, remainder = "\n.bar()\n;")

# Verify multi-statement pull across multiple flush semicolons in one stream
block multiStmtStream:
  let cache = newIdentCache()
  let conf = newConfigRef()
  let src = "if true:\n  echo 1\n;\nproc f() =\n  echo 2\n;\necho 3;\n"
  let stream = llStreamOpen(src)
  var p: Parser
  openParser(p, AbsoluteFile"multi_flush.nim", stream, cache, conf)
  let s1 = parseTopLevelStmt(p)
  doAssert s1.kind == nkIfStmt and p.tok.tokType == tkSemiColon
  let s2 = parseTopLevelStmt(p)
  doAssert s2.kind == nkProcDef and p.tok.tokType == tkSemiColon
  let s3 = parseTopLevelStmt(p)
  doAssert s3.kind == nkCommand and p.tok.tokType == tkSemiColon
  let s4 = parseTopLevelStmt(p)
  doAssert s4.kind == nkEmpty
  doAssert conf.errorCounter == 0
  closeParser(p)

echo "parser semicolon flush passed"
