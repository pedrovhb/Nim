# Lossless Exact Byte-Span & Trivia Arena (`compiler/spans.nim`)

## Problem

Normal `TLineInfo` (`compiler/lineinfos.nim`) is 8 bytes `(line: uint16, col: int16, fileIndex: FileIndex)` with no end offset and no non-doc comments. `when defined(nimpretty)` expands `TLineInfo` to 40 bytes, couples `parser.nim` to `layouter.nim` (which bypasses `SourceProvider`), coalesces comments destructively, and leaves punctuation/raw-string spans incomplete. `when defined(nimsuggest)` `TNode.endInfo` stores `(line, col)` only and omits many grammar productions.

## Architecture & Fix

1. Split `TokType`, `TokTypes`, `tokKeywordLow`, and `tokKeywordHigh` into `compiler/tokenkinds.nim` (re-exported by `compiler/lexer.nim`) so `compiler/spans.nim` stays acyclic (`tokenkinds` <- `spans` <- `lexer` <- `parser`).
2. Added `compiler/spans.nim` following `doc/patterns/portable-spans-and-index-arenas.md` and `doc/patterns/freeze-on-move-builders.md`:
   - 1-based `distinct uint32` handles (`TokenId`, `TriviaId`) and half-open `[off, off + len)` `ByteSpan`s.
   - Affine `SpanBuilder` (`=copy`/`=dup {.error.}`) frozen via `freeze(sink SpanBuilder): SpanIndex` into a pure value, zero-`ref`, ORC-cycle-free `SpanIndex`.
   - `freeze()` partitions inter-token trivia into same-line trailing trivia (up to and including the first newline) vs leading trivia of the next token, and stably sorts/deduplicates `NodeSpanRec` entries (last-write-wins) for O(log N) `spanOf` lookup.
3. Wired opt-in runtime `span*: ptr SpanBuilder` (`nil` default — `sizeof(TLineInfo) == 8` and `sizeof(TNode)` unchanged) into `compiler/nimlexbase.nim` (`hasBom`), `compiler/lexer.nim` (`handleCRLF` line-starts, `skip()` trivia recording without altering `tok.tokType`, `scanComment` exact doc-comment end split, uniform `[tokStartOff, tokEndOff)` in `rawGetTok`), and `compiler/parser.nim` (`curTokId`, `lastConsumedTok`, `recordNodeSpan` across all grammar rules including `dotExpr` UFCS `x.y[:z](a)`, `nkInfix`, `nkPostfix`, `nkTypeSection` starting at `type`, `parseTypeDef`, `parseRoutine`, `parsePragma`, `parseCase`, plus `parseStringWithSpans`).

## Verification

```sh
bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments   --path:. --nimcache:/tmp/nim_test_cache tests/compilerapi/tparser_spans.nim
```
