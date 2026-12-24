# Runtime-Gated Semantic Symbol Recording & Broadened Macro/Template Expansion Capture

## Symptom

1. Semantic symbol occurrence capture (`graph.suggestSymbols`, `suggestSym`, `markUsed`, `onDef`, and `setSuggestDataComplete`) was gated behind compile-time `when defined(nimsuggest)`, forcing any embeddable compiler-API query tool to either recompile the entire compiler with `-d:nimsuggest` (which also bloats `TNode` and `TSym` with `endInfo`/`endInfoImpl`/`allUsagesImpl`) or lose semantic definition/usage indexing.
2. Macro/template expansion inspection (`ideExpand` in `compiler/semexprs.nim:4106-4118`) was likewise gated on `when defined(nimsuggest)`, only matched `nkCall`, `nkCommand`, and routine definitions via exact `n[0].info` equality, missed UFCS dot-calls (`x.myMacro(y)`), infix/prefix macros (`a | b`, `~a`), zero-arg `nkIdent` templates, generalized string literal macros (`cmd"..."`, `fmt"..."`), and custom/user macro pragmas (`{.async.}`), and aborted semantic analysis mid-module via `suggestQuit()` (`raise ESuggestDone`), corrupting warm reusable `ModuleGraph` sessions.
3. Under `conf.ideActive` without `-d:nimsuggest`, `msgs.handleError` could write `~/nimsuggest.log` or invoke `quit(1)` on `fatalMsgs` / `errorMax` even when an embedding host installed `structuredErrorHook` or `structuredErrorHookEx`.

## Expected Behavior

- Standard compiler builds (`--mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments`, without `-d:nimsuggest`) should record `graph.suggestSymbols` whenever `conf.ideActive` is set at runtime, with zero overhead when `conf.ideActive == false` and without changing `sizeof(TNode)`, `sizeof(TSym)`, or `sizeof(TLineInfo)`.
- Centralized macro/template expansion capture should work across all surface syntax forms (ordinary calls, command syntax, UFCS dot-calls, infix/prefix operators, zero-arg templates, `nkCallStrLit`, routine/var/type macro pragmas, and `{.pragma: ...}` user pragmas), support 1-level vs multi-level/full expansion steps, and complete without aborting or corrupting a warm `ModuleGraph`.
- Fatal diagnostics and `errorMax` under `conf.ideActive` with structured error hooks should raise `ERecoverableError` cleanly without writing to stdio or `~/nimsuggest.log`.

## Source-Level Cause

- `compiler/modulegraphs.nim` stubbed `onDef` to `discard` whenever `not defined(nimsuggest)`, and `compiler/suggest.nim` (`suggestSym`, `markUsed`, `onDef`), `compiler/semtempl.nim`, `compiler/semgnrc.nim`, and `compiler/pipelines.nim` gated `suggestSymbols` population behind `when defined(nimsuggest)`.
- `compiler/semexprs.nim` intercepted `ideExpand` only in `semExpr`'s prologue for `{nkCall, nkCommand}` and routine definitions rather than at the actual expansion choke points (`semTemplateExpr`, `semMacroExpr`, and `pragmas.singlePragma`).

## Repair

- `compiler/options.nim`: Added `ExpandCaptureStep`, runtime-gated `expandCapture*` state, runtime-gated `queryType*` expression-type capture state, and `resetExpandCapture` / `resetQueryType` helpers on `ConfigRef` (pure value fields, zero `ref` cycles, zero change to `TNode`/`TSym`/`TLineInfo`).
- `compiler/modulegraphs.nim`, `compiler/suggest.nim`, `compiler/semtempl.nim`, `compiler/semgnrc.nim`, `compiler/pipelines.nim`: Lifted `graph.suggestSymbols` recording, `markUsed` symbol forwarding, `onDef`, file hashing, and `setSuggestDataComplete` from `when defined(nimsuggest)` to runtime `conf.ideActive` (keeping `TNode.endInfo`/`TSym.endInfoImpl`/`TSym.allUsagesImpl` strictly under `when defined(nimsuggest)`).
- `compiler/sem.nim`, `compiler/semexprs.nim`, `compiler/pragmas.nim`: Added centralized `matchesExpandTarget`, `beginExpandCapture`, and `maybeCaptureMacroExpansion` hooks in `semMacroExpr`, `semTemplateExpr`, and `singlePragma` (user pragmas) covering all surface syntax forms without raising `ESuggestDone`, plus lightweight runtime-gated `queryTypeActive` expression-type capture in `semExpr`.
- `compiler/msgs.nim`: Guarded `log(s)` and `quit(conf, msg)` in `handleError` when `conf.ideActive` and structured error hooks are installed so `{.fatal.}` raises `ERecoverableError` cleanly.

## Validation

Verified with:
```sh
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_q_cache tests/compilerapi/tparser_spans.nim
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_q_cache tests/compilerapi/tnimrepl.nim
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_q_cache tests/compilerapi/tnimquery_sem.nim
```
Confirmed `sizeof(TLineInfo) == 8` and `sizeof(TNode)` are unchanged.

## Remaining Limitations

- Legacy `nimsuggest` v1/v2 `ideExpand` (`when defined(nimsuggest)`) remains intact for backwards compatibility with existing `nimsuggest` protocol clients; new embedders (`compiler/nimquery.nim`) use the runtime-gated `expandCapture*` API.
- Multi-level `expandCaptureMaxLevels > 1` records every intermediate step in `expandCaptureSteps` up to `expandCaptureMaxLevels` while capturing the post-sem tree for `expandCaptureAfter`; exact intermediate-depth partial halting without full semantic checking of deeper macros would require re-running without warm-graph preservation.
