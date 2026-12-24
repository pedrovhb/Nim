#
#
#           The Nim Compiler
#        (c) Copyright 2026 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Surgical byte-span source editor and unified diff generator built on top of
## `compiler/spans.nim` half-open UTF-8 `ByteSpan` intervals.

import std/[algorithm, strutils]
import spans

type
  TextEdit* = object
    span*: ByteSpan        ## Half-open [off, off + len) in original source
    replacement*: string   ## Exact UTF-8 replacement bytes

  SpliceError* = object of ValueError

  IndexedEdit = object
    origIdx: int
    edit: TextEdit

proc cmpIndexedEdit(a, b: IndexedEdit): int =
  if a.edit.span.off < b.edit.span.off: -1
  elif a.edit.span.off > b.edit.span.off: 1
  elif a.origIdx < b.origIdx: -1
  elif a.origIdx > b.origIdx: 1
  else: 0

proc sortAndValidate(sourceLen: int; edits: openArray[TextEdit]): seq[IndexedEdit] =
  if sourceLen < 0:
    raise newException(SpliceError, "negative source length")
  result = newSeq[IndexedEdit](edits.len)
  for i, e in edits:
    let off = int(e.span.off)
    let length = int(e.span.len)
    if off > sourceLen or length > sourceLen - off:
      raise newException(SpliceError,
        "edit #" & $i & " span [" & $off & ", " & $(off + length) &
        ") exceeds source length " & $sourceLen)
    result[i] = IndexedEdit(origIdx: i, edit: e)

  if result.len > 1:
    result.sort(cmpIndexedEdit)
    for i in 1 ..< result.len:
      let prev = result[i - 1].edit.span
      let cur = result[i].edit.span
      let prevEnd = prev.off + prev.len
      if prevEnd > cur.off:
        raise newException(SpliceError,
          "overlapping edits #" & $result[i - 1].origIdx & " [" &
          $prev.off & ", " & $prevEnd & ") and #" & $result[i].origIdx &
          " [" & $cur.off & ", " & $(cur.off + cur.len) & ")")

proc validateEdits*(sourceLen: int; edits: openArray[TextEdit]) =
  ## Validates that every edit span lies within `[0, sourceLen]` and that no
  ## two edits overlap. Adjacent zero-length insertions at the same offset are
  ## permitted and preserve their input order. Raises `SpliceError` on failure.
  discard sortAndValidate(sourceLen, edits)

proc validateEdits*(source: string; edits: openArray[TextEdit]) =
  ## Convenience overload validating edits against `source.len`.
  discard sortAndValidate(source.len, edits)

proc applyEdits*(source: string; edits: openArray[TextEdit]): string =
  ## Validates and applies all non-overlapping `edits` to `source` in a single
  ## O(N) pass, preserving untouched bytes verbatim.
  if edits.len == 0:
    return source
  let ordered = sortAndValidate(source.len, edits)

  var outLen = source.len
  for item in ordered:
    outLen = outLen - int(item.edit.span.len) + item.edit.replacement.len
  result = newStringOfCap(max(0, outLen))

  var cursor = 0
  for item in ordered:
    let startOff = int(item.edit.span.off)
    let endOff = startOff + int(item.edit.span.len)
    if startOff > cursor:
      result.add(source[cursor ..< startOff])
    if item.edit.replacement.len > 0:
      result.add(item.edit.replacement)
    cursor = endOff
  if cursor < source.len:
    result.add(source[cursor ..< source.len])

proc splitPhysicalLines(text: string): tuple[lines: seq[string], trailingNl: bool] =
  result = (@[], false)
  if text.len == 0:
    return
  var i = 0
  var lineStart = 0
  while i < text.len:
    if text[i] == '\r':
      result.lines.add(text[lineStart ..< i])
      if i + 1 < text.len and text[i + 1] == '\n':
        inc i, 2
      else:
        inc i
      lineStart = i
      if i == text.len:
        result.trailingNl = true
    elif text[i] == '\n':
      result.lines.add(text[lineStart ..< i])
      inc i
      lineStart = i
      if i == text.len:
        result.trailingNl = true
    else:
      inc i
  if lineStart < text.len:
    result.lines.add(text[lineStart ..< text.len])

proc updateTripleQuoteState(line: string; inTriple: var bool) =
  ## Scans `line` updating whether a Nim triple-quoted string (`"""..."""`)
  ## remains open at end of line, ignoring `"""` inside normal strings and
  ## `#` line comments.
  var i = 0
  let n = line.len
  while i < n:
    if inTriple:
      if line[i] == '"' and i + 2 < n and line[i + 1] == '"' and line[i + 2] == '"' and
          (i + 3 >= n or line[i + 3] != '"'):
        inTriple = false
        inc i, 3
      else:
        inc i
    else:
      let c = line[i]
      if c == '#':
        # Non-block line comment consumes rest of line
        if i + 1 < n and line[i + 1] == '[':
          inc i, 2
        elif i + 2 < n and line[i + 1] == '#' and line[i + 2] == '[':
          inc i, 3
        else:
          break
      elif c == '"':
        if i + 2 < n and line[i + 1] == '"' and line[i + 2] == '"':
          inTriple = true
          inc i, 3
        else:
          # Single-line normal or raw string literal
          let isRaw = i > 0 and line[i - 1] in {'r', 'R', 'a'..'z', 'A'..'Z', '0'..'9', '_'}
          inc i
          while i < n:
            if line[i] == '"':
              if isRaw and i + 1 < n and line[i + 1] == '"':
                inc i, 2
              else:
                inc i
                break
            elif not isRaw and line[i] == '\\' and i + 1 < n:
              inc i, 2
            else:
              inc i
      elif c == '\'':
        inc i
        if i < n and line[i] == '\\':
          inc i, 2
        elif i < n:
          inc i
        if i < n and line[i] == '\'':
          inc i
      else:
        inc i

proc isBlankLine(line: string): bool =
  for ch in line:
    if ch notin {' ', '\t'}:
      return false
  true

proc leadingSpaces(line: string): int =
  result = 0
  while result < line.len and line[result] == ' ':
    inc result

proc indentBlock*(text: string; baseIndent: int; eol = "\n"): string =
  ## Re-indents a multi-line replacement snippet to `baseIndent` leading spaces
  ## (preserving relative indentation across code lines), while leaving
  ## triple-quoted string (`"""..."""`) interiors completely untouched and
  ## keeping blank lines free of trailing spaces.
  if text.len == 0:
    return ""
  let (lines, trailingNl) = splitPhysicalLines(text)
  if lines.len == 0:
    return ""

  var insideTriple = newSeq[bool](lines.len)
  var inTriple = false
  var minIndent = high(int)

  for i, line in lines:
    insideTriple[i] = inTriple
    if not inTriple and not isBlankLine(line):
      let ind = leadingSpaces(line)
      if ind < minIndent:
        minIndent = ind
    updateTripleQuoteState(line, inTriple)

  if minIndent == high(int):
    minIndent = 0
  let prefix = spaces(max(0, baseIndent))

  result = newStringOfCap(text.len + lines.len * max(0, baseIndent))
  for i, line in lines:
    if i > 0:
      result.add(eol)
    if insideTriple[i]:
      result.add(line)
    elif isBlankLine(line):
      discard
    else:
      result.add(prefix)
      if minIndent < line.len:
        result.add(line[minIndent ..< line.len])
  if trailingNl:
    result.add(eol)

type
  DiffOpKind = enum
    doEqual, doDelete, doInsert

  DiffOp = object
    kind: DiffOpKind
    oldIdx: int
    newIdx: int

proc computeDiffOps(a, b: seq[string]): seq[DiffOp] =
  ## Computes a shortest edit script between line sequences `a` and `b`
  ## using Myers' O((N+M)D) algorithm.
  let n = a.len
  let m = b.len
  let maxD = n + m
  if maxD == 0:
    return @[]

  let offset = maxD
  var v = newSeq[int](2 * maxD + 1)
  var trace: seq[seq[int]] = @[]

  var foundD = 0
  block search:
    for d in 0 .. maxD:
      trace.add(v)
      var k = -d
      while k <= d:
        var x: int
        if k == -d or (k != d and v[offset + k - 1] < v[offset + k + 1]):
          x = v[offset + k + 1]
        else:
          x = v[offset + k - 1] + 1
        var y = x - k
        while x < n and y < m and a[x] == b[y]:
          inc x
          inc y
        v[offset + k] = x
        if x >= n and y >= m:
          foundD = d
          break search
        inc k, 2

  # Backtrack from (n, m) to (0, 0)
  var revOps: seq[DiffOp] = @[]
  var x = n
  var y = m
  var d = foundD
  while d > 0:
    let vPrev = trace[d]
    let k = x - y
    var prevK: int
    if k == -d or (k != d and vPrev[offset + k - 1] < vPrev[offset + k + 1]):
      prevK = k + 1
    else:
      prevK = k - 1
    let prevX = vPrev[offset + prevK]
    let prevY = prevX - prevK
    while x > prevX and y > prevY:
      dec x
      dec y
      revOps.add(DiffOp(kind: doEqual, oldIdx: x, newIdx: y))
    if x == prevX:
      dec y
      revOps.add(DiffOp(kind: doInsert, oldIdx: x, newIdx: y))
    else:
      dec x
      revOps.add(DiffOp(kind: doDelete, oldIdx: x, newIdx: y))
    dec d

  while x > 0 and y > 0:
    dec x
    dec y
    revOps.add(DiffOp(kind: doEqual, oldIdx: x, newIdx: y))

  result = newSeq[DiffOp](revOps.len)
  for i in 0 ..< revOps.len:
    result[i] = revOps[revOps.len - 1 - i]

proc unifiedDiff*(path, before, after: string;
                  contextLines = 3): tuple[diff: string, hunks, added, removed: int] =
  ## Computes a standard unified diff between `before` and `after` for `path`,
  ## returning the formatted diff string along with hunk, added-line, and
  ## removed-line counts.
  if before == after:
    return ("", 0, 0, 0)

  let (oldLines, _) = splitPhysicalLines(before)
  let (newLines, _) = splitPhysicalLines(after)
  let ops = computeDiffOps(oldLines, newLines)

  # Identify indices of non-equal ops and group into hunks with contextLines.
  let ctx = max(0, contextLines)
  var changeRanges: seq[tuple[lo, hi: int]] = @[]
  var i = 0
  while i < ops.len:
    if ops[i].kind != doEqual:
      let lo = max(0, i - ctx)
      var j = i
      while j < ops.len:
        if ops[j].kind != doEqual:
          inc j
        else:
          # Look ahead to see if another change falls within 2 * ctx equal lines
          var eqEnd = j
          while eqEnd < ops.len and ops[eqEnd].kind == doEqual:
            inc eqEnd
          if eqEnd < ops.len and eqEnd - j <= 2 * ctx:
            j = eqEnd
          else:
            break
      let hi = min(ops.len - 1, j - 1 + ctx)
      changeRanges.add((lo, hi))
      i = hi + 1
    else:
      inc i

  if changeRanges.len == 0:
    # Only line-ending style changed (e.g., CRLF vs LF) with identical line texts
    return ("", 0, 0, 0)

  var outStr = "--- a/" & path & "\n+++ b/" & path & "\n"
  var totalHunks = 0
  var totalAdded = 0
  var totalRemoved = 0

  for rng in changeRanges:
    inc totalHunks
    var oldCount = 0
    var newCount = 0
    var oldStart = -1
    var newStart = -1
    var body = ""
    for idx in rng.lo .. rng.hi:
      let op = ops[idx]
      case op.kind
      of doEqual:
        if oldStart < 0: oldStart = op.oldIdx + 1
        if newStart < 0: newStart = op.newIdx + 1
        inc oldCount
        inc newCount
        body.add(' ')
        body.add(oldLines[op.oldIdx])
        body.add('\n')
      of doDelete:
        if oldStart < 0: oldStart = op.oldIdx + 1
        if newStart < 0: newStart = op.newIdx + 1
        inc oldCount
        inc totalRemoved
        body.add('-')
        body.add(oldLines[op.oldIdx])
        body.add('\n')
      of doInsert:
        if oldStart < 0: oldStart = op.oldIdx + 1
        if newStart < 0: newStart = op.newIdx + 1
        inc newCount
        inc totalAdded
        body.add('+')
        body.add(newLines[op.newIdx])
        body.add('\n')

    if oldCount == 0:
      oldStart = max(0, oldStart - 1)
    if newCount == 0:
      newStart = max(0, newStart - 1)

    outStr.add("@@ -" & $oldStart & "," & $oldCount &
               " +" & $newStart & "," & $newCount & " @@\n")
    outStr.add(body)

  result = (diff: outStr, hunks: totalHunks, added: totalAdded, removed: totalRemoved)
