#
#
#           The Nim Compiler
#        (c) Copyright 2026 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Runtime opt-in lossless exact UTF-8 byte-span and trivia arena for
## `compiler/lexer.nim` and `compiler/parser.nim`.
##
## Follows `doc/patterns/portable-spans-and-index-arenas.md` and
## `doc/patterns/freeze-on-move-builders.md`:
## - 1-based `distinct uint32` handles (`0` = invalid/none)
## - Half-open `[off, off + len)` `uint32` `ByteSpan` ranges
## - Affine `SpanBuilder` (`=copy`/`=dup {.error.}`) frozen via `freeze(sink SpanBuilder)`
## - Immutable zero-`ref` `SpanIndex` (ORC cycle-free, WASI-portable)

import std/algorithm
import lineinfos, tokenkinds

when not defined(nimCustomAst):
  import astdef
when defined(nimCustomAst):
  import plugins / customast

when defined(nimPreviewSlimSystem):
  import std/assertions

type
  TokenId* = distinct uint32    ## 1-based index into SpanIndex.tokens; 0 = none
  TriviaId* = distinct uint32   ## 1-based index into SpanIndex.trivia; 0 = none

  ByteSpan* = object
    ## Half-open UTF-8 byte range [off, off + len) into raw source text.
    ## Invariant: off + len <= sourceLen. Empty span has len == 0.
    off*: uint32
    len*: uint32

  TriviaKind* = enum
    trSpace            ## Horizontal whitespace (' ', '\t')
    trNewline          ## '\n', '\r\n', '\r'
    trLineComment      ## `# ...` (non-doc, excluding trailing newline)
    trBlockComment     ## `#[ ... ]#` (non-doc, supports nesting)
    trDocLineComment   ## `## ...`
    trDocBlockComment  ## `##[ ... ]##`
    trShebang          ## Leading `#!...` line
    trBom              ## Leading UTF-8 BOM (3 bytes)

  TriviaRec* = object
    kind*: TriviaKind
    span*: ByteSpan
    line*: uint32      ## 1-based start line

  TokenRec* = object
    tokType*: TokType
    span*: ByteSpan              ## Exact raw source bytes of token (incl. quotes, r"", etc.)
    leadingTriviaStart*: uint32  ## 0-based slice start in SpanIndex.trivia
    leadingTriviaLen*: uint16    ## Trivia immediately preceding this token
    trailingTriviaStart*: uint32 ## Same-line trivia after token up to & incl. first newline
    trailingTriviaLen*: uint16
    line*: uint32                ## 1-based start line
    col*: uint16                 ## 0-based start column (bytes from lineStart)
    indent*: int16               ## Lexer tok.indent (-1 if same line)

  NodeSpanRec* = object
    nodeAddr*: uint              ## cast[uint](PNode); stable under non-moving ARC/ORC heap
    span*: ByteSpan              ## Exact token-tight byte span [firstTok.off .. lastTok.endOff)
    firstTok*: TokenId           ## First significant token consumed by this AST node
    lastTok*: TokenId            ## Last significant token consumed by this AST node (inclusive)

  SpanBuilder* = object
    fileIdx*: FileIndex
    sourceLen*: uint32
    isFiltered*: bool            ## True if `#?` source filter ran (offsets index filtered text)
    lineStarts: seq[uint32]      ## 0-based byte offset of each 1-based line (lineStarts[0] == 0)
    trivia: seq[TriviaRec]
    tokens: seq[TokenRec]
    nodes: seq[NodeSpanRec]      ## Appended during parse; sorted by nodeAddr on freeze()
    pendingTriviaStart: uint32

  SpanIndex* = object
    ## Immutable frozen snapshot. Pure value arenas, zero `ref`s -> zero ORC cycles.
    fileIdx*: FileIndex
    sourceLen*: uint32
    isFiltered*: bool
    lineStarts: seq[uint32]
    trivia: seq[TriviaRec]
    tokens: seq[TokenRec]
    nodes: seq[NodeSpanRec]      ## Sorted ascending by nodeAddr for O(log N) binary search

const
  NoToken* = TokenId(0'u32)
  NoTrivia* = TriviaId(0'u32)

# Affine builder: non-copyable, normal `=destroy` allows abandoning on error paths.
proc `=copy`*(dst: var SpanBuilder; src: SpanBuilder)
  {.error: "SpanBuilder cannot be copied; move it into freeze()".}
proc `=dup`*(src: SpanBuilder): SpanBuilder
  {.error: "SpanBuilder cannot be copied; move it into freeze()".}

# Distinct handle operations
func `==`*(a, b: TokenId): bool {.borrow.}
func `<`*(a, b: TokenId): bool {.borrow.}
func `<=`*(a, b: TokenId): bool {.borrow.}
func `$`*(id: TokenId): string {.inline, raises: [].} = $uint32(id)
func isValid*(id: TokenId): bool {.inline, raises: [].} = uint32(id) != 0'u32
func toIdx*(id: TokenId): int {.inline, raises: [].} = int(uint32(id)) - 1

func `==`*(a, b: TriviaId): bool {.borrow.}
func `<`*(a, b: TriviaId): bool {.borrow.}
func `<=`*(a, b: TriviaId): bool {.borrow.}
func `$`*(id: TriviaId): string {.inline, raises: [].} = $uint32(id)
func isValid*(id: TriviaId): bool {.inline, raises: [].} = uint32(id) != 0'u32
func toIdx*(id: TriviaId): int {.inline, raises: [].} = int(uint32(id)) - 1

# ByteSpan helpers
func endOff*(sp: ByteSpan): uint32 {.inline, raises: [].} =
  sp.off + sp.len

func isEmpty*(sp: ByteSpan): bool {.inline, raises: [].} =
  sp.len == 0'u32

func spanBounds*(bufLen: int; sp: ByteSpan): (int, int) {.inline.} =
  ## Maps (off, len) to inclusive (lo, hi) bounds for `toOpenArray`,
  ## representing empty spans cleanly as (off, off - 1) for any off in 0..bufLen.
  let lo = int(sp.off)
  doAssert lo <= bufLen and int(sp.len) <= bufLen - lo
  (lo, lo + int(sp.len) - 1)

func slice*(source: string; sp: ByteSpan): string {.raises: [].} =
  ## Returns the exact raw UTF-8 substring covered by `sp`.
  let (lo, hi) = spanBounds(source.len, sp)
  if hi < lo:
    return ""
  result = newString(hi - lo + 1)
  for i in 0 .. (hi - lo):
    result[i] = source[lo + i]

# Builder construction & mutation
proc initSpanBuilder*(fileIdx: FileIndex; sourceLen: uint32 = 0'u32;
                      isFiltered = false): SpanBuilder {.raises: [].} =
  SpanBuilder(
    fileIdx: fileIdx,
    sourceLen: sourceLen,
    isFiltered: isFiltered,
    lineStarts: @[0'u32],
    trivia: @[],
    tokens: @[],
    nodes: @[],
    pendingTriviaStart: 0'u32
  )

proc recordLineStart*(b: var SpanBuilder; off: uint32) {.inline, raises: [].} =
  if b.lineStarts.len == 0 or off > b.lineStarts[^1]:
    b.lineStarts.add(off)

proc recordTrivia*(b: var SpanBuilder; kind: TriviaKind;
                   startOff, endOff, line: uint32) {.inline, raises: [].} =
  if endOff > startOff:
    b.trivia.add(TriviaRec(
      kind: kind,
      span: ByteSpan(off: startOff, len: endOff - startOff),
      line: line
    ))
    if endOff > b.sourceLen:
      b.sourceLen = endOff

proc recordToken*(b: var SpanBuilder; tokType: TokType;
                  startOff, endOff, line: uint32;
                  col, indent: int): TokenId {.raises: [].} =
  let pendingLen = b.trivia.len - int(b.pendingTriviaStart)
  # Avoid duplicating repeated trailing tkEof calls at the same EOF position.
  if tokType == tkEof and b.tokens.len > 0 and
      b.tokens[^1].tokType == tkEof and pendingLen == 0 and
      b.tokens[^1].span.off == startOff and endOff == startOff:
    return TokenId(uint32(b.tokens.len))

  let clampedLen =
    if pendingLen <= 0: 0'u16
    elif pendingLen > int(high(uint16)): high(uint16)
    else: uint16(pendingLen)
  let clampedCol =
    if col <= 0: 0'u16
    elif col > int(high(uint16)): high(uint16)
    else: uint16(col)
  let clampedIndent =
    if indent < int(low(int16)): low(int16)
    elif indent > int(high(int16)): high(int16)
    else: int16(indent)
  let tokLen = if endOff >= startOff: endOff - startOff else: 0'u32

  b.tokens.add(TokenRec(
    tokType: tokType,
    span: ByteSpan(off: startOff, len: tokLen),
    leadingTriviaStart: b.pendingTriviaStart,
    leadingTriviaLen: clampedLen,
    trailingTriviaStart: 0'u32,
    trailingTriviaLen: 0'u16,
    line: line,
    col: clampedCol,
    indent: clampedIndent
  ))
  b.pendingTriviaStart = uint32(b.trivia.len)
  if endOff > b.sourceLen:
    b.sourceLen = endOff
  result = TokenId(uint32(b.tokens.len))

func latestTokenId*(b: SpanBuilder): TokenId {.inline, raises: [].} =
  TokenId(uint32(b.tokens.len))

proc firstTokOf*(b: SpanBuilder; n: PNode): TokenId {.raises: [].} =
  ## Finds the most recently recorded `firstTok` for `n` by scanning backwards
  ## from the builder tail (typically O(1) for just-parsed child expressions).
  if n == nil:
    return NoToken
  let target = cast[uint](n)
  var i = b.nodes.len - 1
  while i >= 0:
    if b.nodes[i].nodeAddr == target:
      return b.nodes[i].firstTok
    dec i
  NoToken

proc lastTokOf*(b: SpanBuilder; n: PNode): TokenId {.raises: [].} =
  ## Finds the most recently recorded `lastTok` for `n` by scanning backwards
  ## from the builder tail.
  if n == nil:
    return NoToken
  let target = cast[uint](n)
  var i = b.nodes.len - 1
  while i >= 0:
    if b.nodes[i].nodeAddr == target:
      return b.nodes[i].lastTok
    dec i
  NoToken

proc recordNode*(b: var SpanBuilder; n: PNode;
                 firstTok, lastTok: TokenId) {.raises: [].} =
  if n == nil or not firstTok.isValid or not lastTok.isValid:
    return
  let lo = if firstTok <= lastTok: firstTok else: lastTok
  let hi = if lastTok >= firstTok: lastTok else: firstTok
  let loIdx = lo.toIdx
  let hiIdx = hi.toIdx
  if loIdx < 0 or hiIdx >= b.tokens.len:
    return
  let startOff = b.tokens[loIdx].span.off
  let endOff = b.tokens[hiIdx].span.endOff
  let spanLen = if endOff >= startOff: endOff - startOff else: 0'u32
  b.nodes.add(NodeSpanRec(
    nodeAddr: cast[uint](n),
    span: ByteSpan(off: startOff, len: spanLen),
    firstTok: lo,
    lastTok: hi
  ))

proc cmpNodeSpanRec(a, b: NodeSpanRec): int {.raises: [].} =
  if a.nodeAddr < b.nodeAddr: -1
  elif a.nodeAddr > b.nodeAddr: 1
  else: 0

proc freeze*(b: sink SpanBuilder): SpanIndex {.raises: [].} =
  ## Partitions leading vs same-line trailing trivia (up to and including the
  ## first newline after each token), sorts node spans by `nodeAddr`
  ## deduplicating last-write-wins, and moves all buffers into an immutable
  ## `SpanIndex` with zero copies.
  var local = ensureMove(b)
  let fileIdxVal = local.fileIdx
  let sourceLenVal = local.sourceLen
  let isFilteredVal = local.isFiltered
  var lineStartsVal = move(local.lineStarts)
  var triviaVal = move(local.trivia)
  var tokensVal = move(local.tokens)
  var nodesVal = move(local.nodes)
  let pendingStart = local.pendingTriviaStart
  wasMoved(local)

  if lineStartsVal.len == 0:
    lineStartsVal.add(0'u32)

  # Partition inter-token trivia: same-line trivia after tokens[i-1] up to and
  # including its first trNewline becomes tokens[i-1].trailingTrivia; the rest
  # remains tokens[i].leadingTrivia.
  for i in 1 ..< tokensVal.len:
    let tStart = tokensVal[i].leadingTriviaStart
    let tLen = int(tokensVal[i].leadingTriviaLen)
    if tLen == 0:
      continue
    var splitCount = 0
    while splitCount < tLen:
      let tr = triviaVal[int(tStart) + splitCount]
      if tr.kind in {trBom, trShebang}:
        break
      inc splitCount
      if tr.kind == trNewline:
        break
    tokensVal[i - 1].trailingTriviaStart = tStart
    tokensVal[i - 1].trailingTriviaLen = uint16(splitCount)
    tokensVal[i].leadingTriviaStart = tStart + uint32(splitCount)
    tokensVal[i].leadingTriviaLen = uint16(tLen - splitCount)

  # Attach any unattached tail trivia (if lexing stopped before tkEof).
  if tokensVal.len > 0 and int(pendingStart) < triviaVal.len:
    let rem = triviaVal.len - int(pendingStart)
    let clampedRem = if rem > int(high(uint16)): high(uint16) else: uint16(rem)
    tokensVal[^1].trailingTriviaStart = pendingStart
    tokensVal[^1].trailingTriviaLen = clampedRem

  # Stable sort by nodeAddr, then deduplicate keeping the last entry per nodeAddr.
  if nodesVal.len > 1:
    nodesVal.sort(cmpNodeSpanRec)
    var writeIdx = 0
    for readIdx in 0 ..< nodesVal.len:
      if readIdx + 1 < nodesVal.len and
          nodesVal[readIdx].nodeAddr == nodesVal[readIdx + 1].nodeAddr:
        continue
      if writeIdx != readIdx:
        nodesVal[writeIdx] = nodesVal[readIdx]
      inc writeIdx
    nodesVal.setLen(writeIdx)

  SpanIndex(
    fileIdx: fileIdxVal,
    sourceLen: sourceLenVal,
    isFiltered: isFilteredVal,
    lineStarts: lineStartsVal,
    trivia: triviaVal,
    tokens: tokensVal,
    nodes: nodesVal
  )

# Zero-copy read-only views on frozen SpanIndex
func tokens*(idx: SpanIndex): lent seq[TokenRec] {.inline, raises: [].} =
  idx.tokens

func trivia*(idx: SpanIndex): lent seq[TriviaRec] {.inline, raises: [].} =
  idx.trivia

func lineStarts*(idx: SpanIndex): lent seq[uint32] {.inline, raises: [].} =
  idx.lineStarts

func nodes*(idx: SpanIndex): lent seq[NodeSpanRec] {.inline, raises: [].} =
  idx.nodes

func token*(idx: SpanIndex; id: TokenId): lent TokenRec {.inline.} =
  doAssert id.isValid
  idx.tokens[id.toIdx]

func triviaAt*(idx: SpanIndex; id: TriviaId): lent TriviaRec {.inline.} =
  doAssert id.isValid
  idx.trivia[id.toIdx]

func leadingTrivia*(idx: SpanIndex; id: TokenId): seq[TriviaRec] {.raises: [].} =
  if not id.isValid or id.toIdx >= idx.tokens.len:
    return @[]
  let t = idx.tokens[id.toIdx]
  let n = int(t.leadingTriviaLen)
  result = newSeq[TriviaRec](n)
  let base = int(t.leadingTriviaStart)
  for i in 0 ..< n:
    result[i] = idx.trivia[base + i]

func trailingTrivia*(idx: SpanIndex; id: TokenId): seq[TriviaRec] {.raises: [].} =
  if not id.isValid or id.toIdx >= idx.tokens.len:
    return @[]
  let t = idx.tokens[id.toIdx]
  let n = int(t.trailingTriviaLen)
  result = newSeq[TriviaRec](n)
  let base = int(t.trailingTriviaStart)
  for i in 0 ..< n:
    result[i] = idx.trivia[base + i]

func findNodeIdx(idx: SpanIndex; n: PNode): int {.raises: [].} =
  if n == nil or idx.nodes.len == 0:
    return -1
  let target = cast[uint](n)
  var lo = 0
  var hi = idx.nodes.len - 1
  while lo <= hi:
    let mid = lo + ((hi - lo) shr 1)
    let cur = idx.nodes[mid].nodeAddr
    if cur == target:
      return mid
    elif cur < target:
      lo = mid + 1
    else:
      hi = mid - 1
  -1

func hasSpan*(idx: SpanIndex; n: PNode): bool {.inline, raises: [].} =
  idx.findNodeIdx(n) >= 0

func spanOf*(idx: SpanIndex; n: PNode): ByteSpan {.raises: [].} =
  let i = idx.findNodeIdx(n)
  if i >= 0: idx.nodes[i].span
  else: ByteSpan(off: 0'u32, len: 0'u32)

func nodeTokRange*(idx: SpanIndex; n: PNode): tuple[firstTok, lastTok: TokenId] {.raises: [].} =
  let i = idx.findNodeIdx(n)
  if i >= 0: (idx.nodes[i].firstTok, idx.nodes[i].lastTok)
  else: (NoToken, NoToken)

func expandedDeclSpan*(idx: SpanIndex; n: PNode;
                       includeLeadingDocs = true;
                       includeTrailingLineComment = true;
                       includeTrailingNewline = false): ByteSpan {.raises: [].} =
  ## Computes an expanded declaration span around `n` suitable for surgical
  ## refactoring (delete/move/replace):
  ## - When `includeLeadingDocs` is true, extends backwards across immediately
  ##   adjacent leading doc comments (`##` / `##[...]##` tokens or doc trivia)
  ##   separated by at most one newline (no blank line or intervening non-doc
  ##   comment).
  ## - When `includeTrailingLineComment` is true, extends forward across any
  ##   same-line trailing `# ...`, `#[...]#`, or `## ...` comment.
  ## - When `includeTrailingNewline` is true, extends forward to include the
  ##   same-line terminating newline.
  let (firstTok, lastTok) = idx.nodeTokRange(n)
  if not firstTok.isValid or not lastTok.isValid:
    return ByteSpan(off: 0'u32, len: 0'u32)

  var startOff = idx.tokens[firstTok.toIdx].span.off
  var endOff = idx.tokens[lastTok.toIdx].span.endOff

  if includeLeadingDocs:
    # 1. Check doc trivia directly in firstTok's leadingTrivia (if present).
    let firstRec = idx.tokens[firstTok.toIdx]
    var k = int(firstRec.leadingTriviaLen) - 1
    var sawNewlines = 0
    while k >= 0:
      let tr = idx.trivia[int(firstRec.leadingTriviaStart) + k]
      case tr.kind
      of trSpace:
        dec k
      of trNewline:
        inc sawNewlines
        if sawNewlines > 1: break
        dec k
      of trDocLineComment, trDocBlockComment:
        startOff = tr.span.off
        sawNewlines = 0
        dec k
      else:
        break

    # 2. Walk backwards across adjacent `tkComment` (`##` / `##[...]##`) tokens.
    var curIdx = firstTok.toIdx
    while curIdx > 0:
      let prevIdx = curIdx - 1
      let prevTok = idx.tokens[prevIdx]
      if prevTok.tokType != tkComment:
        break
      let curTok = idx.tokens[curIdx]
      var newlines = 0
      var clean = true
      for j in 0 ..< int(prevTok.trailingTriviaLen):
        let tr = idx.trivia[int(prevTok.trailingTriviaStart) + j]
        if tr.kind == trNewline: inc newlines
        elif tr.kind != trSpace: clean = false; break
      if clean:
        for j in 0 ..< int(curTok.leadingTriviaLen):
          let tr = idx.trivia[int(curTok.leadingTriviaStart) + j]
          if tr.kind == trNewline: inc newlines
          elif tr.kind != trSpace: clean = false; break
      if clean and newlines <= 1:
        startOff = prevTok.span.off
        curIdx = prevIdx
      else:
        break

  if includeTrailingLineComment or includeTrailingNewline:
    let lastIdx = lastTok.toIdx
    var tailTok = idx.tokens[lastIdx]
    # Check if a same-line `## ...` doc comment token immediately follows lastTok.
    if includeTrailingLineComment and lastIdx + 1 < idx.tokens.len:
      let nextTok = idx.tokens[lastIdx + 1]
      if nextTok.tokType == tkComment and nextTok.line == tailTok.line:
        var onlySameLineSpace = true
        for j in 0 ..< int(tailTok.trailingTriviaLen):
          if idx.trivia[int(tailTok.trailingTriviaStart) + j].kind != trSpace:
            onlySameLineSpace = false
            break
        if onlySameLineSpace:
          for j in 0 ..< int(nextTok.leadingTriviaLen):
            if idx.trivia[int(nextTok.leadingTriviaStart) + j].kind != trSpace:
              onlySameLineSpace = false
              break
        if onlySameLineSpace:
          endOff = nextTok.span.endOff
          tailTok = nextTok

    for j in 0 ..< int(tailTok.trailingTriviaLen):
      let tr = idx.trivia[int(tailTok.trailingTriviaStart) + j]
      case tr.kind
      of trLineComment, trBlockComment, trDocLineComment, trDocBlockComment:
        if includeTrailingLineComment:
          endOff = tr.span.endOff
      of trNewline:
        if includeTrailingNewline:
          endOff = tr.span.endOff
        break
      else:
        discard

  ByteSpan(off: startOff, len: if endOff >= startOff: endOff - startOff else: 0'u32)

func byteToLineCol*(idx: SpanIndex; off: uint32): tuple[line, col: int] {.raises: [].} =
  ## Maps a 0-based UTF-8 byte offset to 1-based `line` and 0-based byte `col`.
  if idx.lineStarts.len == 0:
    return (1, int(off))
  let clamped = min(off, idx.sourceLen)
  var lo = 0
  var hi = idx.lineStarts.len - 1
  while lo < hi:
    let mid = lo + ((hi - lo + 1) shr 1)
    if idx.lineStarts[mid] <= clamped:
      lo = mid
    else:
      hi = mid - 1
  (line: lo + 1, col: int(clamped - idx.lineStarts[lo]))

func lineColToByte*(idx: SpanIndex; line, col: int): uint32 {.raises: [].} =
  ## Maps 1-based `line` and 0-based byte `col` to a clamped 0-based byte offset.
  if idx.lineStarts.len == 0 or line <= 1:
    let c = if col > 0: uint32(col) else: 0'u32
    return min(idx.sourceLen, c)
  if line > idx.lineStarts.len:
    return idx.sourceLen
  let base = idx.lineStarts[line - 1]
  let c = if col > 0: uint32(col) else: 0'u32
  if c >= idx.sourceLen - base:
    idx.sourceLen
  else:
    base + c

func tokenAtByte*(idx: SpanIndex; off: uint32): TokenId {.raises: [].} =
  ## Returns the 1-based `TokenId` covering byte offset `off`, or `NoToken`
  ## if `off` lies inside trivia or out of range.
  if idx.tokens.len == 0:
    return NoToken
  var lo = 0
  var hi = idx.tokens.len - 1
  while lo <= hi:
    let mid = lo + ((hi - lo) shr 1)
    let sp = idx.tokens[mid].span
    if sp.len == 0'u32:
      if off < sp.off:
        hi = mid - 1
      elif off > sp.off:
        lo = mid + 1
      else:
        return TokenId(uint32(mid + 1))
    elif off < sp.off:
      hi = mid - 1
    elif off >= sp.endOff:
      lo = mid + 1
    else:
      return TokenId(uint32(mid + 1))
  NoToken

func tokenAtLineCol*(idx: SpanIndex; line, col: int): TokenId {.inline, raises: [].} =
  idx.tokenAtByte(idx.lineColToByte(line, col))

func reconstruct*(idx: SpanIndex; source: string): string {.raises: [].} =
  ## Losslessly reconstructs `source` by concatenating every token's leading
  ## trivia, raw token bytes, and trailing trivia in order.
  result = newStringOfCap(source.len)
  for i in 0 ..< idx.tokens.len:
    let t = idx.tokens[i]
    let leadBase = int(t.leadingTriviaStart)
    for k in 0 ..< int(t.leadingTriviaLen):
      result.add(slice(source, idx.trivia[leadBase + k].span))
    result.add(slice(source, t.span))
    let trailBase = int(t.trailingTriviaStart)
    for k in 0 ..< int(t.trailingTriviaLen):
      result.add(slice(source, idx.trivia[trailBase + k].span))
