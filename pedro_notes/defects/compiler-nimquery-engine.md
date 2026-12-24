# Defect / Feature Note: Embeddable In-Process Query Engine (`compiler/nimquery.nim`)

## Problem

Tooling hosts (such as `nimsh`, IDE servers, refactoring engines, and WASI
sandboxes) previously had to either shell out to `nim check` / `nimsuggest`
subprocesses (paying cold `system.nim` + stdlib recompile costs on every edit
and parsing unstructured stdout text) or stitch together private compiler
internals (`ModuleGraph`, `ConfigRef`, `SuggestSymbolDatabase`, `sempass2`,
`parser.parseStringWithSpans`) with ad-hoc boilerplate. Several subtle hazards
exist when reusing a `ModuleGraph` in-process across multiple checks:

1. **Virtual overlay canonicalization:** `os.expandFilename` raises `OSError`
   for unsaved/virtual files that do not exist on disk yet, breaking speculative
   multi-file refactors and WASI hosts.
2. **Import-stack leak across repeated checks:** `pipelines.compilePipelineProject`
   appends `projectFile` to `graph.importStack` without popping it on exit,
   which causes stale entries across repeated in-process checks on one warm
   `ModuleGraph`.
3. **Diagnostic & stdout isolation:** Embedded hosts must capture structured
   `TMsgKind`, `hintCode`, `warningAsError`, instantiation `msgContext`, and
   exact byte ranges without leaking `{.fatal.}` or `echo` output to stdio, and
   must avoid ORC reference cycles between `ConfigRef` hooks and the session.
4. **Selective warm invalidation:** Editing a leaf module, included file, or
   `staticRead` asset must evict only affected modules and their transitive
   reverse dependents while keeping `system` and unchanged stdlib/user modules
   warm in RAM.

## Fix

Added `compiler/nimquery.nim` implementing a layered, WASI-safe, warm-reusable
in-process query engine:

- **Layer 0 (`OverlaySourceProvider`):** Wraps native storage or any
  `SourceProvider` with in-memory `overlays`, virtual `deleted` entries,
  symlink-aware `canonicalize` that never raises `OSError` on non-existent
  virtual files, and transactional `withTempOverlay` rollback.
- **Layer 1 (Syntax & Spans):** `parseSourceWithSpans`, `parseWithSpans`,
  `outline`, `extractImports`, and `syntacticCalls` built on `compiler/spans.nim`
  — always succeeds on broken projects with verbatim `signature` slices, exact
  `ByteSpan`s, Nim-exact overload grouping, and UFCS/command/infix/prefix/
  `nkCallStrLit` call extraction.
- **Layer 2 (Structured Diagnostics):** `checkFile` and `checkProject` using
  transient `structuredErrorHookEx` and `writelnHook` hooks, `errorOutputs = {}`,
  `importStack` save/restore, `ERecoverableError`/`ESuggestDone`/`ValueError`
  isolation, and `SpanIndex` byte-range decoration.
- **Layer 3 (Semantic & Macro Queries):** `defAt`, `usesAt`, `typeAt` (warm
  symbol fast-path + targeted `queryTypeActive` fallback), `effectsAt`
  (`raises`, `tags`, `forbids`, `requires`, `ensures`, `gcsafe`,
  `noSideEffect`, `effectsDelayed`), and `expandMacroAt` (runtime-gated,
  non-aborting capture across all surface syntaxes).
- **Layer 4 (Warm Reuse):** `newQuerySession`, `preloadStdlib`,
  `syncAndInvalidate` (content-hash diffing + `inclToMod` + `conf.icFileReads`
  + reverse `graph.deps`/`graph.importDeps` BFS -> selective
  `modulegraphs.invalidateModule`), and `close` (breaking all hook/provider
  references cleanly for ORC).

## Verification

- `tests/compilerapi/tnimquery_syntax.nim`
- `tests/compilerapi/tnimquery_check.nim`
- `tests/compilerapi/tnimquery_sem.nim`
- `tests/compilerapi/tnimquery_warm.nim`
