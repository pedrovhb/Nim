#
#
#           The Nim Compiler
#        (c) Copyright 2026 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Embeddable, overlay-aware, warm-reusable in-process query engine for Nim.
##
## Organized in five layers:
## - Layer 0: `OverlaySourceProvider` (in-memory overlays + virtual files over
##   native filesystem or any `SourceProvider`, WASI-safe).
## - Layer 1: Syntax-only parsing (`parseWithSpans`, `parseSourceWithSpans`),
##   structural `outline`, `extractImports`, and `syntacticCalls` — always
##   succeeds even on broken projects without invoking `sem`.
## - Layer 2: Structured diagnostics (`checkFile`, `checkProject`) via
##   `structuredErrorHookEx` with stdout/stderr suppression and `ByteSpan`
##   decoration.
## - Layer 3: Semantic & macro queries (`defAt`, `usesAt`, `typeAt`,
##   `effectsAt`, `expandMacroAt`) backed by runtime-gated `conf.ideActive`,
##   `graph.suggestSymbols`, `sempass2` effect lists, and non-aborting macro
##   expansion capture.
## - Layer 4: Warm `ModuleGraph` reuse (`newQuerySession`, `preloadStdlib`,
##   `syncAndInvalidate`, `close`) preserving `system` and unchanged modules
##   across iterative edits.

import
  std/[os, strutils, sets, tables, options, algorithm, hashes, intsets, strtabs, compilesettings],
  ../dist/checksums/src/checksums/sha1,
  ast, astdef, lineinfos, idents, pathutils,
  msgs, lexer, parser, spans, sourcesplice,
  modulegraphs, pipelines, condsyms, types, renderer,
  suggestsymdb

import ./options as compopts

when not defined(wasi) and not defined(emscripten):
  import std/monotimes
  import nimconf, llstream, scriptconfig

when defined(nimPreviewSlimSystem):
  import std/[assertions, syncio]

export
  spans.ByteSpan, spans.SpanIndex, spans.slice, spans.spanOf,
  spans.expandedDeclSpan, spans.byteToLineCol, spans.lineColToByte,
  spans.tokenAtByte, spans.tokenAtLineCol, spans.endOff,
  sourcesplice.TextEdit, sourcesplice.SpliceError, sourcesplice.applyEdits,
  sourcesplice.indentBlock

# =============================================================================
# Public Types
# =============================================================================

type
  OverlaySourceProvider* = ref object
    base*: SourceProvider
    overlays*: Table[AbsoluteFile, string]
    deleted*: HashSet[AbsoluteFile]
    contentHashes*: Table[AbsoluteFile, SecureHash]
    provider*: SourceProvider

  QuerySeverity* = enum
    qsHint, qsWarning, qsError

  QueryDiagContext* = object
    file*: AbsoluteFile
    line*, col*: int
    msg*: string

  QueryDiagnostic* = object
    severity*: QuerySeverity
    msgKind*: TMsgKind
    hintCode*: string
    isWarningAsError*: bool
    file*: AbsoluteFile
    line*: int       ## 1-based
    col*: int        ## 0-based
    startByte*: int  ## -1 if unavailable
    endByte*: int    ## -1 if unavailable
    msg*: string
    context*: seq[QueryDiagContext]

  ParsedUnit* = object
    file*: AbsoluteFile
    fileIdx*: FileIndex
    source*: string
    ast*: PNode
    spans*: SpanIndex
    diagnostics*: seq[QueryDiagnostic]

  OutlineKind* = enum
    okProc, okFunc, okMethod, okIterator, okMacro, okTemplate, okConverter,
    okType, okConst, okLet, okVar, okImport, okExport, okInclude, okFromImport,
    okField, okEnumField

  OutlineParam* = object
    name*: string
    typ*: string
    defaultVal*: string
    isVar*: bool
    isSink*: bool
    isLent*: bool
    isStatic*: bool
    pragmas*: seq[string]
    span*: ByteSpan

  OutlineField* = object
    name*: string
    typ*: string
    exported*: bool
    pragmas*: seq[string]
    doc*: string
    discriminator*: string
    branchValues*: seq[string]
    span*: ByteSpan

  OutlineItem* = object
    kind*: OutlineKind
    name*: string
    exported*: bool
    declSpan*: ByteSpan
    nameSpan*: ByteSpan
    signatureSpan*: ByteSpan
    bodySpan*: ByteSpan
    expandedSpan*: ByteSpan
    signature*: string
    returnType*: string
    genericParams*: seq[string]
    pragmas*: seq[string]
    params*: seq[OutlineParam]
    fields*: seq[OutlineField]
    docComment*: string
    startLine*, endLine*: int
    startCol*, endCol*: int
    indent*: int
    overloadIndex*: int
    overloadCount*: int
    children*: seq[OutlineItem]

  ImportKind* = enum
    ikImport, ikFromImport, ikImportExcept, ikInclude, ikExport

  ImportItem* = object
    kind*: ImportKind
    modulePath*: string
    alias*: string
    symbols*: seq[string]
    span*: ByteSpan
    line*, col*: int

  SyntacticCallSite* = object
    calleeName*: string
    receiver*: string
    isUfcs*: bool
    isCommand*: bool
    isInfix*: bool
    isPrefix*: bool
    isCallStrLit*: bool
    argCount*: int
    callSpan*: ByteSpan
    calleeSpan*: ByteSpan
    argSpans*: seq[ByteSpan]
    enclosingDecl*: string
    line*, col*: int

  CheckResult* = object
    ok*: bool
    entryFile*: AbsoluteFile
    diagnostics*: seq[QueryDiagnostic]
    errors*: seq[QueryDiagnostic]
    warnings*: seq[QueryDiagnostic]
    hints*: seq[QueryDiagnostic]
    capturedStdout*: seq[string]
    elapsedMs*: float64
    recompiledModules*: int

  SymbolHit* = object
    symbolId*: string
    name*: string
    qualifiedName*: string
    symKind*: TSymKind
    signature*: string
    doc*: string
    file*: AbsoluteFile
    line*, col*: int
    span*: ByteSpan
    isDef*: bool
    isMacroExpanded*: bool
    enclosingDecl*: string

  TypeQueryResult* = object
    found*: bool
    exprText*: string
    displayType*: string
    resolvedType*: string
    typeKind*: TTypeKind
    fields*: seq[tuple[name, typ: string]]
    defFile*: AbsoluteFile
    defLine*, defCol*: int
    isGenericInst*: bool

  EffectSummary* = object
    found*: bool
    symName*: string
    symKind*: TSymKind
    signature*: string
    raisesKnown*: bool
    raises*: seq[string]
    tagsKnown*: bool
    tags*: seq[string]
    forbids*: seq[string]
    requires*: seq[string]
    ensures*: seq[string]
    isGcSafe*: bool
    isNoSideEffect*: bool
    hasSideEffect*: bool
    effectsDelayed*: bool

  MacroExpansionStep* = object
    callee*: string
    symKind*: string
    beforeCode*: string
    afterCode*: string
    line*, col*: int
    depth*: int

  MacroExpansionResult* = object
    found*: bool
    callee*: string
    symKind*: string
    levels*: int
    beforeCode*: string
    expandedCode*: string
    steps*: seq[MacroExpansionStep]
    file*: AbsoluteFile
    line*, col*: int
    span*: ByteSpan

  SpanCacheEntry = object
    hash: SecureHash
    unit: ParsedUnit
    outlineItems: seq[OutlineItem]
    hasOutline: bool

  NotesFingerprint = tuple[
    notes: TNoteKinds,
    mainNotes: TNoteKinds,
    warnAsErr: TNoteKinds
  ]

  QuerySession* = ref object
    conf*: ConfigRef
    cache*: IdentCache
    graph*: ModuleGraph
    overlay*: OverlaySourceProvider
    stdlibPath*: string
    preloadedModules*: seq[string]
    spanCache: Table[AbsoluteFile, SpanCacheEntry]
    diagCache: Table[FileIndex, CheckResult]
    modDiags: Table[FileIndex, seq[QueryDiagnostic]]
    errorModules: IntSet
    loadedConfigDirs: HashSet[string]
    loadedConfigFiles: HashSet[string]
    lastNotesFp: NotesFingerprint
    hasNotesFp: bool
    closed*: bool

# =============================================================================
# Identifier Normalization Helpers
# =============================================================================

func nimIdentNorm*(s: string): string =
  ## Exact Nim identifier normalization: first char is case-sensitive;
  ## remaining chars ignore ASCII case and `_`.
  if s.len == 0:
    return ""
  result = newStringOfCap(s.len)
  result.add(s[0])
  for i in 1 ..< s.len:
    let ch = s[i]
    if ch != '_':
      result.add(toLowerAscii(ch))

proc hash*(x: AbsoluteFile): Hash {.inline.} = hash(x.string)

func nimIdentEq*(a, b: string): bool {.inline.} =
  if a.len == 0 or b.len == 0:
    return a.len == b.len
  if a[0] != b[0]:
    return false
  nimIdentNorm(a) == nimIdentNorm(b)

# =============================================================================
# Layer 0: OverlaySourceProvider (Native + WASI, Zero Disk Writes)
# =============================================================================

proc canonicalizeNativeSafe(path: AbsoluteFile): AbsoluteFile =
  ## Canonicalizes a native path without raising OSError on virtual files that
  ## do not exist on disk yet, while still resolving symlinks on the deepest
  ## existing ancestor directory.
  if path.isEmpty:
    return path
  when defined(wasi) or defined(emscripten):
    return AbsoluteFile(normalizedPath(path.string))
  else:
    let raw = path.string
    let absStr =
      if isAbsolute(raw): normalizedPath(raw)
      else: normalizedPath(getCurrentDir() / raw)
    if fileExists(absStr) or dirExists(absStr):
      try:
        return AbsoluteFile(expandFilename(absStr))
      except OSError:
        return AbsoluteFile(absStr)
    # Virtual/unsaved path: walk up until an existing parent directory is found.
    var cur = absStr
    var tail: seq[string] = @[]
    while cur.len > 0:
      let (parent, name) = splitPath(cur)
      if name.len == 0 or parent == cur:
        break
      tail.add(name)
      cur = parent
      if dirExists(cur):
        try:
          cur = expandFilename(cur)
        except OSError:
          discard
        break
    var joined = cur
    for i in countdown(tail.high, 0):
      joined = joined / tail[i]
    result = AbsoluteFile(normalizedPath(joined))

proc canonicalize*(ov: OverlaySourceProvider; path: AbsoluteFile): AbsoluteFile =
  if path.isEmpty:
    return path
  if ov != nil and ov.base != nil and ov.base.canonicalize != nil:
    try:
      return ov.base.canonicalize(path)
    except OSError:
      return AbsoluteFile(normalizedPath(path.string))
  canonicalizeNativeSafe(path)

proc newOverlayProvider*(base: SourceProvider = nil): OverlaySourceProvider =
  let ov = OverlaySourceProvider(
    base: base,
    overlays: initTable[AbsoluteFile, string](),
    deleted: initHashSet[AbsoluteFile](),
    contentHashes: initTable[AbsoluteFile, SecureHash]()
  )
  ov.provider = SourceProvider(
    canonicalize: proc(p: AbsoluteFile): AbsoluteFile {.gcsafe.} =
      ov.canonicalize(p),
    exists: proc(p: AbsoluteFile): bool {.gcsafe.} =
      let c = ov.canonicalize(p)
      if c in ov.deleted:
        return false
      if ov.overlays.hasKey(c):
        return true
      if ov.base != nil:
        return ov.base.exists(c)
      when not defined(wasi) and not defined(emscripten):
        fileExists(c.string)
      else:
        false,
    read: proc(p: AbsoluteFile): string {.gcsafe.} =
      let c = ov.canonicalize(p)
      if c in ov.deleted:
        raise newException(IOError, "file deleted in overlay: " & c.string)
      if ov.overlays.hasKey(c):
        return ov.overlays[c]
      if ov.base != nil:
        return ov.base.read(c)
      when not defined(wasi) and not defined(emscripten):
        readFile(c.string)
      else:
        raise newException(IOError, "virtual source not found: " & c.string),
    listFiles: proc(dir: AbsoluteDir): seq[AbsoluteFile] {.gcsafe.} =
      let cdir = AbsoluteDir(ov.canonicalize(AbsoluteFile(dir.string)).string)
      var seen = initHashSet[string]()
      var acc: seq[AbsoluteFile] = @[]
      if ov.base != nil:
        if ov.base.listFiles != nil:
          for f in ov.base.listFiles(cdir):
            let cf = ov.canonicalize(f)
            if cf notin ov.deleted and cf.string notin seen:
              seen.incl(cf.string)
              acc.add(cf)
      else:
        when not defined(wasi) and not defined(emscripten):
          if dirExists(cdir.string):
            for kind, entry in walkDir(cdir.string):
              if kind in {pcFile, pcLinkToFile}:
                let cf = ov.canonicalize(AbsoluteFile(entry))
                if cf notin ov.deleted and cf.string notin seen:
                  seen.incl(cf.string)
                  acc.add(cf)
      for ovPath in ov.overlays.keys:
        if ovPath notin ov.deleted:
          let parentDir = AbsoluteDir(ov.canonicalize(AbsoluteFile(splitFile(ovPath.string).dir)).string)
          if parentDir == cdir and ovPath.string notin seen:
            seen.incl(ovPath.string)
            acc.add(ovPath)
      acc.sort(proc(a, b: AbsoluteFile): int = cmp(a.string, b.string))
      acc,
    packageName: proc(p: AbsoluteFile): string {.gcsafe.} =
      if ov.base != nil and ov.base.packageName != nil:
        ov.base.packageName(ov.canonicalize(p))
      else:
        ""
  )
  ov

proc setOverlay*(ov: OverlaySourceProvider; path: AbsoluteFile; content: string) =
  let c = ov.canonicalize(path)
  ov.deleted.excl(c)
  ov.overlays[c] = content

proc clearOverlay*(ov: OverlaySourceProvider; path: AbsoluteFile) =
  let c = ov.canonicalize(path)
  ov.overlays.del(c)

proc clearAllOverlays*(ov: OverlaySourceProvider) =
  ov.overlays.clear()
  ov.deleted.clear()

proc markDeleted*(ov: OverlaySourceProvider; path: AbsoluteFile) =
  let c = ov.canonicalize(path)
  ov.overlays.del(c)
  ov.deleted.incl(c)

proc clearDeleted*(ov: OverlaySourceProvider; path: AbsoluteFile) =
  let c = ov.canonicalize(path)
  ov.deleted.excl(c)

proc close*(ov: OverlaySourceProvider) =
  if ov != nil:
    ov.provider = nil
    ov.overlays.clear()
    ov.deleted.clear()
    ov.contentHashes.clear()

template withTempOverlay*(ov: OverlaySourceProvider; path: AbsoluteFile;
                          content: string; body: untyped) =
  block:
    let tmpOv = ov
    let tmpCanon = tmpOv.canonicalize(path)
    let hadPrev = tmpOv.overlays.hasKey(tmpCanon)
    let prevContent = if hadPrev: tmpOv.overlays[tmpCanon] else: ""
    let wasDeleted = tmpCanon in tmpOv.deleted
    tmpOv.setOverlay(tmpCanon, content)
    try:
      body
    finally:
      if hadPrev:
        tmpOv.overlays[tmpCanon] = prevContent
      else:
        tmpOv.overlays.del(tmpCanon)
      if wasDeleted:
        tmpOv.deleted.incl(tmpCanon)
      else:
        tmpOv.deleted.excl(tmpCanon)

# =============================================================================
# Internal Diagnostic & Span Utilities
# =============================================================================

proc mapSeverity(sev: Severity): QuerySeverity {.inline.} =
  case sev
  of Severity.Hint: qsHint
  of Severity.Warning: qsWarning
  of Severity.Error: qsError

proc collectMsgContext(conf: ConfigRef): seq[QueryDiagContext] =
  result = @[]
  for entry in conf.m.msgContext:
    result.add QueryDiagContext(
      file: AbsoluteFile(toFullPath(conf, entry.info)),
      line: toLinenumber(entry.info),
      col: toColumn(entry.info),
      msg: entry.detail
    )

proc fillDiagByteRange(d: var QueryDiagnostic; idx: SpanIndex) =
  if d.line <= 0:
    d.startByte = -1
    d.endByte = -1
    return
  let c = if d.col >= 0: d.col else: 0
  let tid = idx.tokenAtLineCol(d.line, c)
  if tid.isValid:
    let sp = idx.token(tid).span
    d.startByte = int(sp.off)
    d.endByte = int(sp.endOff)
  else:
    let off = int(idx.lineColToByte(d.line, c))
    d.startByte = off
    d.endByte = off

proc nowMs(): float64 {.inline.} =
  when not defined(wasi) and not defined(emscripten):
    float64(getMonoTime().ticks) / 1_000_000.0
  else:
    0.0

proc tryReadSource(ov: OverlaySourceProvider; path: AbsoluteFile;
                   content: var string): bool =
  if ov == nil or ov.provider == nil or path.isEmpty:
    return false
  let c = ov.canonicalize(path)
  if not ov.provider.exists(c):
    return false
  try:
    content = ov.provider.read(c)
    true
  except IOError, OSError:
    false

# =============================================================================
# Layer 1: Syntax-Only Parsing, Outline, Imports, and Syntactic Calls
# =============================================================================

proc parseSourceWithSpans*(file: AbsoluteFile; source: string): ParsedUnit =
  ## Parses `source` into an AST + frozen lossless `SpanIndex` without running
  ## semantic analysis. Always succeeds (collecting syntax errors as structured
  ## `QueryDiagnostic` entries) even on malformed code.
  let conf = newConfigRef()
  conf.ideActive = true
  conf.m.errorOutputs = {}
  conf.hintProcessingDots = false
  conf.setErrorMaxHighMaybe()
  excl(conf.notes, hintProcessing)
  excl(conf.mainPackageNotes, hintProcessing)

  var diags: seq[QueryDiagnostic] = @[]
  conf.writelnHook = proc(output: string) {.gcsafe.} =
    discard
  conf.structuredErrorHookEx = proc(c: ConfigRef; info: TLineInfo;
                                    msgKind: TMsgKind; msg: string;
                                    severity: Severity) {.gcsafe.} =
    let hcode =
      if msgKind in warnMin..hintMax and msgKind != hintUserRaw: $msgKind
      else: ""
    let isWae = (msgKind in warnMin..hintMax) and (msgKind in c.warningAsErrors)
    diags.add QueryDiagnostic(
      severity: mapSeverity(severity),
      msgKind: msgKind,
      hintCode: hcode,
      isWarningAsError: isWae,
      file: if info.fileIndex != InvalidFileIdx: AbsoluteFile(toFullPath(c, info)) else: file,
      line: toLinenumber(info),
      col: toColumn(info),
      startByte: -1,
      endByte: -1,
      msg: msg,
      context: collectMsgContext(c)
    )
  defer:
    conf.structuredErrorHookEx = nil
    conf.writelnHook = nil

  let cache = newIdentCache()
  var astNode: PNode = nil
  var spanIdx = SpanIndex()
  var fIdx = InvalidFileIdx
  try:
    let parsed = parseStringWithSpans(source, cache, conf, file.string)
    astNode = parsed.ast
    spanIdx = parsed.spans
    fIdx = spanIdx.fileIdx
  except ERecoverableError, ESuggestDone, ValueError:
    if astNode == nil:
      astNode = newNode(nkStmtList)

  for i in 0 ..< diags.len:
    fillDiagByteRange(diags[i], spanIdx)

  ParsedUnit(
    file: file,
    fileIdx: fIdx,
    source: source,
    ast: astNode,
    spans: spanIdx,
    diagnostics: diags
  )

proc parseWithSpans*(sess: QuerySession; file: AbsoluteFile): ParsedUnit =
  ## Reads `file` through `sess.overlay` (zero disk writes, respects overlays)
  ## and parses it with exact byte spans.
  let canon = sess.overlay.canonicalize(file)
  var src = ""
  if not tryReadSource(sess.overlay, canon, src):
    raise newException(IOError, "cannot read source file: " & canon.string)
  parseSourceWithSpans(canon, src)

proc getOrParseSpans(sess: QuerySession; file: AbsoluteFile;
                     unit: var ParsedUnit): bool =
  let canon = sess.overlay.canonicalize(file)
  var src = ""
  if not tryReadSource(sess.overlay, canon, src):
    return false
  let h = secureHash(src)
  if sess.spanCache.hasKey(canon) and sess.spanCache[canon].hash == h:
    unit = sess.spanCache[canon].unit
    return true
  unit = parseSourceWithSpans(canon, src)
  sess.spanCache[canon] = SpanCacheEntry(hash: h, unit: unit, hasOutline: false)
  true

# --- AST / Span Extraction Helpers for Layer 1 ---

proc unwrapNameNode(n: PNode; name: var string; exported: var bool;
                    nameNode: var PNode; extraPragmas: var seq[string]) =
  exported = false
  name = ""
  nameNode = n
  if n == nil:
    return
  var cur = n
  while cur != nil:
    case cur.kind
    of nkPragmaExpr:
      if cur.len >= 2 and cur[1].kind == nkPragma:
        for p in cur[1]:
          extraPragmas.add renderTree(p, {renderNoComments})
      cur = cur[0]
    of nkPostfix:
      if cur.len >= 2:
        if cur[0].kind == nkIdent and cur[0].ident.s == "*":
          exported = true
        cur = cur[1]
      else:
        break
    of nkAccQuoted:
      nameNode = cur
      var parts = ""
      for ch in cur:
        if ch.kind == nkIdent:
          parts.add ch.ident.s
        else:
          parts.add renderTree(ch, {renderNoComments})
      name = parts
      return
    of nkIdent:
      nameNode = cur
      name = cur.ident.s
      return
    of nkSym:
      nameNode = cur
      name = cur.sym.name.s
      return
    else:
      nameNode = cur
      name = renderTree(cur, {renderNoComments})
      return

proc extractPragmas(n: PNode; unit: ParsedUnit; dst: var seq[string]) =
  if n == nil or n.kind != nkPragma:
    return
  for p in n:
    let sp = unit.spans.spanOf(p)
    let txt =
      if sp.len > 0'u32: slice(unit.source, sp).strip()
      else: renderTree(p, {renderNoComments})
    if txt.len > 0:
      dst.add txt

proc extractGenericParams(n: PNode; unit: ParsedUnit): seq[string] =
  result = @[]
  if n == nil or n.kind != nkGenericParams:
    return
  for ch in n:
    let sp = unit.spans.spanOf(ch)
    let txt =
      if sp.len > 0'u32: slice(unit.source, sp).strip()
      else: renderTree(ch, {renderNoComments})
    if txt.len > 0:
      result.add txt

proc nodeText(unit: ParsedUnit; n: PNode): string =
  if n == nil or n.kind == nkEmpty:
    return ""
  let sp = unit.spans.spanOf(n)
  if sp.len > 0'u32:
    slice(unit.source, sp).strip()
  else:
    renderTree(n, {renderNoComments}).strip()

proc extractRoutineParams(paramsNode: PNode; unit: ParsedUnit;
                          outParams: var seq[OutlineParam];
                          outReturn: var string) =
  outParams = @[]
  outReturn = ""
  if paramsNode == nil or paramsNode.kind != nkFormalParams or paramsNode.len == 0:
    return
  if paramsNode[0].kind != nkEmpty:
    outReturn = nodeText(unit, paramsNode[0])
  for i in 1 ..< paramsNode.len:
    let idef = paramsNode[i]
    if idef.kind != nkIdentDefs or idef.len < 3:
      continue
    let typNode = idef[^2]
    let defNode = idef[^1]
    let typStr = nodeText(unit, typNode)
    let defStr = nodeText(unit, defNode)
    var isVar, isSink, isLent, isStatic = false
    if typNode != nil:
      case typNode.kind
      of nkVarTy: isVar = true
      of nkStaticTy: isStatic = true
      of nkCommand, nkCall:
        if typNode.len >= 1 and typNode[0].kind == nkIdent:
          case nimIdentNorm(typNode[0].ident.s)
          of "sink": isSink = true
          of "lent": isLent = true
          of "var": isVar = true
          of "static": isStatic = true
          else: discard
      of nkBracketExpr:
        if typNode.len >= 1 and typNode[0].kind == nkIdent:
          case nimIdentNorm(typNode[0].ident.s)
          of "sink": isSink = true
          of "lent": isLent = true
          of "static": isStatic = true
          else: discard
      else:
        if typStr.startsWith("sink ") or typStr.startsWith("sink["): isSink = true
        elif typStr.startsWith("lent ") or typStr.startsWith("lent["): isLent = true
        elif typStr.startsWith("var ") or typStr.startsWith("var["): isVar = true
        elif typStr.startsWith("static ") or typStr.startsWith("static["): isStatic = true
    let idefSpan = unit.spans.spanOf(idef)
    for j in 0 ..< idef.len - 2:
      var pname = ""
      var dummyExp = false
      var dummyNode: PNode = nil
      var pPragmas: seq[string] = @[]
      unwrapNameNode(idef[j], pname, dummyExp, dummyNode, pPragmas)
      outParams.add OutlineParam(
        name: pname,
        typ: typStr,
        defaultVal: defStr,
        isVar: isVar,
        isSink: isSink,
        isLent: isLent,
        isStatic: isStatic,
        pragmas: pPragmas,
        span: idefSpan
      )

proc extractDocComment(unit: ParsedUnit; n: PNode): string =
  if n == nil:
    return ""
  var parts: seq[string] = @[]
  if n.comment.len > 0:
    parts.add n.comment.strip()
  # Also inspect leading adjacent `tkComment` tokens right before `n` when
  # `n.comment` is empty (e.g. leading `##` above a proc or type).
  if parts.len == 0:
    let (firstTok, _) = unit.spans.nodeTokRange(n)
    if firstTok.isValid:
      var docToks: seq[string] = @[]
      var curIdx = firstTok.toIdx
      while curIdx > 0:
        let prevIdx = curIdx - 1
        let prevTok = unit.spans.token(TokenId(uint32(prevIdx + 1)))
        if prevTok.tokType != tkComment:
          break
        # Check at most 1 newline between prevTok and curTok
        let curTokId = TokenId(uint32(curIdx + 1))
        let prevTokId = TokenId(uint32(prevIdx + 1))
        var newlines = 0
        var clean = true
        for tr in unit.spans.trailingTrivia(prevTokId):
          if tr.kind == trNewline: inc newlines
          elif tr.kind != trSpace: clean = false; break
        if clean:
          for tr in unit.spans.leadingTrivia(curTokId):
            if tr.kind == trNewline: inc newlines
            elif tr.kind != trSpace: clean = false; break
        if clean and newlines <= 1:
          var raw = slice(unit.source, prevTok.span).strip()
          if raw.startsWith("##[") and raw.endsWith("]##") and raw.len >= 6:
            raw = raw[3 ..< raw.len - 3].strip()
          elif raw.startsWith("##"):
            raw = raw[2 .. ^1].strip()
          docToks.add raw
          curIdx = prevIdx
        else:
          break
      if docToks.len > 0:
        docToks.reverse()
        parts.add docToks.join("\n")
  # Also check first child of body for `nkCommentStmt` (for routines).
  if n.kind in routineDefs and n.len > bodyPos and n[bodyPos] != nil:
    let body = n[bodyPos]
    if body.kind == nkStmtList and body.len > 0 and body[0].kind == nkCommentStmt:
      let bc = body[0].comment.strip()
      if bc.len > 0 and bc notin parts:
        parts.add bc
  parts.join("\n")

proc lineIndentAt(unit: ParsedUnit; line: int): int =
  if line <= 0:
    return 0
  let off = int(unit.spans.lineColToByte(line, 0))
  var p = off
  while p < unit.source.len and unit.source[p] in {' ', '\t'}:
    inc p
  p - off

proc routineSignatureSpan(unit: ParsedUnit; n: PNode; declSpan, bodySpan: ByteSpan): ByteSpan =
  if declSpan.len == 0'u32:
    return declSpan
  if bodySpan.len == 0'u32:
    return declSpan
  let (declFirst, _) = unit.spans.nodeTokRange(n)
  let (bodyFirst, _) = unit.spans.nodeTokRange(n[bodyPos])
  if not declFirst.isValid or not bodyFirst.isValid:
    return declSpan
  var idx = bodyFirst.toIdx - 1
  let lo = declFirst.toIdx
  while idx >= lo:
    let tok = unit.spans.token(TokenId(uint32(idx + 1)))
    if tok.tokType != tkEquals:
      let endOff = tok.span.endOff
      if endOff >= declSpan.off:
        return ByteSpan(off: declSpan.off, len: endOff - declSpan.off)
      break
    dec idx
  declSpan

proc firstLineSpan(unit: ParsedUnit; sp: ByteSpan): ByteSpan =
  if sp.len == 0'u32:
    return sp
  let s = int(sp.off)
  let e = min(unit.source.len, int(sp.endOff))
  var p = s
  while p < e and unit.source[p] notin {'\r', '\n'}:
    inc p
  while p > s and unit.source[p - 1] in {' ', '\t'}:
    dec p
  ByteSpan(off: sp.off, len: uint32(p - s))

proc collectRecFieldsOutline(unit: ParsedUnit; rec: PNode; disc: string;
                             branches: seq[string];
                             outFields: var seq[OutlineField];
                             outChildren: var seq[OutlineItem]) =
  if rec == nil:
    return
  case rec.kind
  of nkRecList:
    for ch in rec:
      collectRecFieldsOutline(unit, ch, disc, branches, outFields, outChildren)
  of nkRecCase:
    if rec.len == 0:
      return
    var discName = ""
    if rec[0].kind == nkIdentDefs and rec[0].len >= 1:
      var exp = false
      var nn: PNode = nil
      var pr: seq[string] = @[]
      unwrapNameNode(rec[0][0], discName, exp, nn, pr)
    collectRecFieldsOutline(unit, rec[0], disc, branches, outFields, outChildren)
    for i in 1 ..< rec.len:
      let br = rec[i]
      if br.kind == nkOfBranch and br.len >= 2:
        var vals: seq[string] = @[]
        for k in 0 ..< br.len - 1:
          vals.add nodeText(unit, br[k])
        collectRecFieldsOutline(unit, br[^1], discName, vals, outFields, outChildren)
      elif br.kind == nkElse and br.len >= 1:
        collectRecFieldsOutline(unit, br[0], discName, @["else"], outFields, outChildren)
  of nkIdentDefs:
    if rec.len < 3:
      return
    let typStr = nodeText(unit, rec[^2])
    let recSpan = unit.spans.spanOf(rec)
    let docStr = extractDocComment(unit, rec)
    for j in 0 ..< rec.len - 2:
      var fname = ""
      var fexp = false
      var fnode: PNode = nil
      var fpragmas: seq[string] = @[]
      unwrapNameNode(rec[j], fname, fexp, fnode, fpragmas)
      let fsp = unit.spans.spanOf(fnode)
      let (sl, sc) = unit.spans.byteToLineCol(recSpan.off)
      let (el, ec) = unit.spans.byteToLineCol(recSpan.endOff)
      outFields.add OutlineField(
        name: fname,
        typ: typStr,
        exported: fexp,
        pragmas: fpragmas,
        doc: docStr,
        discriminator: disc,
        branchValues: branches,
        span: recSpan
      )
      outChildren.add OutlineItem(
        kind: okField,
        name: fname,
        exported: fexp,
        declSpan: recSpan,
        nameSpan: fsp,
        signatureSpan: recSpan,
        expandedSpan: unit.spans.expandedDeclSpan(rec),
        signature: nodeText(unit, rec),
        pragmas: fpragmas,
        docComment: docStr,
        startLine: sl, endLine: el, startCol: sc, endCol: ec,
        indent: lineIndentAt(unit, sl)
      )
  else:
    discard

proc extractTypeFields(unit: ParsedUnit; typeBody: PNode;
                       outFields: var seq[OutlineField];
                       outChildren: var seq[OutlineItem]) =
  if typeBody == nil:
    return
  var cur = typeBody
  if cur.kind in {nkRefTy, nkPtrTy, nkDistinctTy} and cur.len > 0:
    cur = cur[0]
  case cur.kind
  of nkObjectTy:
    if cur.len >= 3 and cur[2] != nil:
      collectRecFieldsOutline(unit, cur[2], "", @[], outFields, outChildren)
  of nkTupleTy:
    for ch in cur:
      collectRecFieldsOutline(unit, ch, "", @[], outFields, outChildren)
  of nkEnumTy:
    for ch in cur:
      if ch.kind == nkEmpty:
        continue
      let sp = unit.spans.spanOf(ch)
      var ename = ""
      var eexp = false
      var enode: PNode = nil
      var epragmas: seq[string] = @[]
      if ch.kind == nkEnumFieldDef and ch.len >= 1:
        unwrapNameNode(ch[0], ename, eexp, enode, epragmas)
      else:
        unwrapNameNode(ch, ename, eexp, enode, epragmas)
      let (sl, sc) = unit.spans.byteToLineCol(sp.off)
      let (el, ec) = unit.spans.byteToLineCol(sp.endOff)
      let docStr = extractDocComment(unit, ch)
      outFields.add OutlineField(
        name: ename,
        typ: "",
        exported: true,
        pragmas: epragmas,
        doc: docStr,
        span: sp
      )
      outChildren.add OutlineItem(
        kind: okEnumField,
        name: ename,
        exported: true,
        declSpan: sp,
        nameSpan: unit.spans.spanOf(enode),
        signatureSpan: sp,
        expandedSpan: unit.spans.expandedDeclSpan(ch),
        signature: nodeText(unit, ch),
        docComment: docStr,
        startLine: sl, endLine: el, startCol: sc, endCol: ec,
        indent: lineIndentAt(unit, sl)
      )
  else:
    discard

proc assignOverloadIndices(items: var seq[OutlineItem]) =
  var counts = initTable[string, int]()
  for it in items:
    if it.name.len > 0 and it.kind notin {okImport, okExport, okInclude, okFromImport}:
      let k = nimIdentNorm(it.name)
      counts[k] = counts.getOrDefault(k) + 1
  var seen = initTable[string, int]()
  for i in 0 ..< items.len:
    if items[i].name.len > 0 and items[i].kind notin {okImport, okExport, okInclude, okFromImport}:
      let k = nimIdentNorm(items[i].name)
      let idx = seen.getOrDefault(k)
      seen[k] = idx + 1
      items[i].overloadIndex = idx
      items[i].overloadCount = counts[k]
    if items[i].children.len > 0:
      assignOverloadIndices(items[i].children)

proc collectOutlineStmts(unit: ParsedUnit; n: PNode; items: var seq[OutlineItem];
                         nestedOnly: bool = false) =
  if n == nil:
    return
  case n.kind
  of nkStmtList, nkStmtListExpr:
    for ch in n:
      collectOutlineStmts(unit, ch, items, nestedOnly)
  of nkWhenStmt:
    for br in n:
      if br.kind in {nkElifBranch, nkElse} and br.len > 0:
        collectOutlineStmts(unit, br[^1], items, nestedOnly)
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef,
      nkMacroDef, nkTemplateDef, nkConverterDef:
    let ok =
      case n.kind
      of nkProcDef: okProc
      of nkFuncDef: okFunc
      of nkMethodDef: okMethod
      of nkIteratorDef: okIterator
      of nkMacroDef: okMacro
      of nkTemplateDef: okTemplate
      else: okConverter
    var name = ""
    var exported = false
    var nameNode: PNode = nil
    var pragmas: seq[string] = @[]
    if n.len > namePos:
      unwrapNameNode(n[namePos], name, exported, nameNode, pragmas)
    if n.len > pragmasPos:
      extractPragmas(n[pragmasPos], unit, pragmas)
    let declSp = unit.spans.spanOf(n)
    let nameSp = unit.spans.spanOf(nameNode)
    let bodySp =
      if n.len > bodyPos and n[bodyPos] != nil and n[bodyPos].kind != nkEmpty:
        unit.spans.spanOf(n[bodyPos])
      else:
        ByteSpan()
    let sigSp = routineSignatureSpan(unit, n, declSp, bodySp)
    let expSp = unit.spans.expandedDeclSpan(n)
    let (sl, sc) = unit.spans.byteToLineCol(declSp.off)
    let (el, ec) = unit.spans.byteToLineCol(declSp.endOff)
    var params: seq[OutlineParam] = @[]
    var retType = ""
    if n.len > paramsPos:
      extractRoutineParams(n[paramsPos], unit, params, retType)
    let genParams =
      if n.len > genericParamsPos: extractGenericParams(n[genericParamsPos], unit)
      else: @[]
    var children: seq[OutlineItem] = @[]
    if n.len > bodyPos and n[bodyPos] != nil and n[bodyPos].kind != nkEmpty:
      collectOutlineStmts(unit, n[bodyPos], children, nestedOnly = true)
    items.add OutlineItem(
      kind: ok,
      name: name,
      exported: exported,
      declSpan: declSp,
      nameSpan: nameSp,
      signatureSpan: sigSp,
      bodySpan: bodySp,
      expandedSpan: expSp,
      signature: slice(unit.source, sigSp).strip(),
      returnType: retType,
      genericParams: genParams,
      pragmas: pragmas,
      params: params,
      docComment: extractDocComment(unit, n),
      startLine: sl, endLine: el, startCol: sc, endCol: ec,
      indent: lineIndentAt(unit, sl),
      children: children
    )
  of nkTypeSection:
    for td in n:
      if td.kind != nkTypeDef or td.len < 3:
        continue
      var name = ""
      var exported = false
      var nameNode: PNode = nil
      var pragmas: seq[string] = @[]
      unwrapNameNode(td[0], name, exported, nameNode, pragmas)
      let declSp = unit.spans.spanOf(td)
      let nameSp = unit.spans.spanOf(nameNode)
      let bodySp = if td[2].kind != nkEmpty: unit.spans.spanOf(td[2]) else: ByteSpan()
      let sigSp = firstLineSpan(unit, declSp)
      let expSp = unit.spans.expandedDeclSpan(td)
      let (sl, sc) = unit.spans.byteToLineCol(declSp.off)
      let (el, ec) = unit.spans.byteToLineCol(declSp.endOff)
      var fields: seq[OutlineField] = @[]
      var children: seq[OutlineItem] = @[]
      extractTypeFields(unit, td[2], fields, children)
      items.add OutlineItem(
        kind: okType,
        name: name,
        exported: exported,
        declSpan: declSp,
        nameSpan: nameSp,
        signatureSpan: sigSp,
        bodySpan: bodySp,
        expandedSpan: expSp,
        signature: slice(unit.source, sigSp).strip(),
        genericParams: extractGenericParams(td[1], unit),
        pragmas: pragmas,
        fields: fields,
        docComment: extractDocComment(unit, td),
        startLine: sl, endLine: el, startCol: sc, endCol: ec,
        indent: lineIndentAt(unit, sl),
        children: children
      )
  of nkConstSection, nkLetSection, nkVarSection:
    if nestedOnly:
      return
    let ok =
      case n.kind
      of nkConstSection: okConst
      of nkLetSection: okLet
      else: okVar
    for def in n:
      if def.kind in {nkConstDef, nkIdentDefs} and def.len >= 3:
        let declSp = unit.spans.spanOf(def)
        let bodySp = if def[^1].kind != nkEmpty: unit.spans.spanOf(def[^1]) else: ByteSpan()
        let sigSp = firstLineSpan(unit, declSp)
        let expSp = unit.spans.expandedDeclSpan(def)
        let (sl, sc) = unit.spans.byteToLineCol(declSp.off)
        let (el, ec) = unit.spans.byteToLineCol(declSp.endOff)
        let docStr = extractDocComment(unit, def)
        for j in 0 ..< def.len - 2:
          var name = ""
          var exported = false
          var nameNode: PNode = nil
          var pragmas: seq[string] = @[]
          unwrapNameNode(def[j], name, exported, nameNode, pragmas)
          items.add OutlineItem(
            kind: ok,
            name: name,
            exported: exported,
            declSpan: declSp,
            nameSpan: unit.spans.spanOf(nameNode),
            signatureSpan: sigSp,
            bodySpan: bodySp,
            expandedSpan: expSp,
            signature: slice(unit.source, sigSp).strip(),
            pragmas: pragmas,
            docComment: docStr,
            startLine: sl, endLine: el, startCol: sc, endCol: ec,
            indent: lineIndentAt(unit, sl)
          )
      elif def.kind == nkVarTuple and def.len >= 3:
        let declSp = unit.spans.spanOf(def)
        let sigSp = firstLineSpan(unit, declSp)
        let (sl, sc) = unit.spans.byteToLineCol(declSp.off)
        let (el, ec) = unit.spans.byteToLineCol(declSp.endOff)
        for j in 0 ..< def.len - 2:
          var name = ""
          var exported = false
          var nameNode: PNode = nil
          var pragmas: seq[string] = @[]
          unwrapNameNode(def[j], name, exported, nameNode, pragmas)
          items.add OutlineItem(
            kind: ok,
            name: name,
            exported: exported,
            declSpan: declSp,
            nameSpan: unit.spans.spanOf(nameNode),
            signatureSpan: sigSp,
            expandedSpan: unit.spans.expandedDeclSpan(def),
            signature: slice(unit.source, sigSp).strip(),
            pragmas: pragmas,
            startLine: sl, endLine: el, startCol: sc, endCol: ec,
            indent: lineIndentAt(unit, sl)
          )
  of nkImportStmt, nkImportExceptStmt, nkFromStmt, nkIncludeStmt,
      nkExportStmt, nkExportExceptStmt:
    if nestedOnly:
      return
    let ok =
      case n.kind
      of nkImportStmt, nkImportExceptStmt: okImport
      of nkFromStmt: okFromImport
      of nkIncludeStmt: okInclude
      else: okExport
    let declSp = unit.spans.spanOf(n)
    let sigSp = firstLineSpan(unit, declSp)
    let (sl, sc) = unit.spans.byteToLineCol(declSp.off)
    let (el, ec) = unit.spans.byteToLineCol(declSp.endOff)
    items.add OutlineItem(
      kind: ok,
      name: "",
      declSpan: declSp,
      signatureSpan: sigSp,
      expandedSpan: unit.spans.expandedDeclSpan(n),
      signature: slice(unit.source, sigSp).strip(),
      startLine: sl, endLine: el, startCol: sc, endCol: ec,
      indent: lineIndentAt(unit, sl)
    )
  else:
    discard

proc outline*(unit: ParsedUnit): seq[OutlineItem] =
  result = @[]
  if unit.ast == nil:
    return
  collectOutlineStmts(unit, unit.ast, result, nestedOnly = false)
  assignOverloadIndices(result)

# --- Import Extraction ---

proc stripQuotes(s: string): string =
  if s.len >= 2 and s[0] == '"' and s[^1] == '"':
    s[1 ..< s.len - 1]
  else:
    s

proc expandImportExpr(unit: ParsedUnit; n: PNode; kind: ImportKind;
                      prefix: string; stmtSpan: ByteSpan;
                      outItems: var seq[ImportItem]) =
  if n == nil:
    return
  let sp = block:
    let s = unit.spans.spanOf(n)
    if s.len > 0'u32: s else: stmtSpan
  let (line, col) = unit.spans.byteToLineCol(sp.off)
  case n.kind
  of nkInfix:
    if n.len == 3 and n[0].kind == nkIdent and n[0].ident.s == "as":
      let modPath = stripQuotes(nodeText(unit, n[1]))
      let fullPath = if prefix.len > 0: prefix & "/" & modPath else: modPath
      outItems.add ImportItem(
        kind: kind,
        modulePath: fullPath,
        alias: nodeText(unit, n[2]),
        span: sp,
        line: line, col: col
      )
    elif n.len == 3 and n[0].kind == nkIdent and n[0].ident.s == "/" and
        n[2].kind == nkBracket:
      let pfx = stripQuotes(nodeText(unit, n[1]))
      let combined = if prefix.len > 0: prefix & "/" & pfx else: pfx
      for ch in n[2]:
        expandImportExpr(unit, ch, kind, combined, stmtSpan, outItems)
    else:
      let modPath = stripQuotes(nodeText(unit, n))
      let fullPath = if prefix.len > 0: prefix & "/" & modPath else: modPath
      outItems.add ImportItem(
        kind: kind,
        modulePath: fullPath,
        span: sp,
        line: line, col: col
      )
  of nkBracket:
    for ch in n:
      expandImportExpr(unit, ch, kind, prefix, stmtSpan, outItems)
  else:
    let modPath = stripQuotes(nodeText(unit, n))
    let fullPath = if prefix.len > 0: prefix & "/" & modPath else: modPath
    outItems.add ImportItem(
      kind: kind,
      modulePath: fullPath,
      span: sp,
      line: line, col: col
    )

proc collectImportsWalk(unit: ParsedUnit; n: PNode; outItems: var seq[ImportItem]) =
  if n == nil:
    return
  case n.kind
  of nkImportStmt:
    let sp = unit.spans.spanOf(n)
    for ch in n:
      expandImportExpr(unit, ch, ikImport, "", sp, outItems)
  of nkImportExceptStmt:
    if n.len >= 1:
      let sp = unit.spans.spanOf(n)
      let (line, col) = unit.spans.byteToLineCol(sp.off)
      var syms: seq[string] = @[]
      for i in 1 ..< n.len:
        syms.add nodeText(unit, n[i])
      outItems.add ImportItem(
        kind: ikImportExcept,
        modulePath: stripQuotes(nodeText(unit, n[0])),
        symbols: syms,
        span: sp,
        line: line, col: col
      )
  of nkFromStmt:
    if n.len >= 1:
      let sp = unit.spans.spanOf(n)
      let (line, col) = unit.spans.byteToLineCol(sp.off)
      var syms: seq[string] = @[]
      for i in 1 ..< n.len:
        syms.add nodeText(unit, n[i])
      outItems.add ImportItem(
        kind: ikFromImport,
        modulePath: stripQuotes(nodeText(unit, n[0])),
        symbols: syms,
        span: sp,
        line: line, col: col
      )
  of nkIncludeStmt:
    let sp = unit.spans.spanOf(n)
    for ch in n:
      expandImportExpr(unit, ch, ikInclude, "", sp, outItems)
  of nkExportStmt, nkExportExceptStmt:
    let sp = unit.spans.spanOf(n)
    if n.kind == nkExportExceptStmt and n.len >= 1:
      let (line, col) = unit.spans.byteToLineCol(sp.off)
      var syms: seq[string] = @[]
      for i in 1 ..< n.len:
        syms.add nodeText(unit, n[i])
      outItems.add ImportItem(
        kind: ikExport,
        modulePath: stripQuotes(nodeText(unit, n[0])),
        symbols: syms,
        span: sp,
        line: line, col: col
      )
    else:
      for ch in n:
        expandImportExpr(unit, ch, ikExport, "", sp, outItems)
  else:
    if n.kind notin nkLiterals + {nkIdent, nkSym, nkCommentStmt, nkEmpty}:
      for ch in n:
        collectImportsWalk(unit, ch, outItems)

proc extractImports*(unit: ParsedUnit): seq[ImportItem] =
  result = @[]
  if unit.ast == nil:
    return
  collectImportsWalk(unit, unit.ast, result)

# --- Syntactic Call Site Extraction ---

proc calleeIdentName(unit: ParsedUnit; n: PNode; calleeNode: var PNode): string =
  if n == nil:
    calleeNode = nil
    return ""
  var cur = n
  while cur != nil and cur.kind == nkBracketExpr and cur.len > 0:
    cur = cur[0]
  calleeNode = cur
  case cur.kind
  of nkIdent: cur.ident.s
  of nkSym: cur.sym.name.s
  of nkAccQuoted:
    var s = ""
    for ch in cur:
      s.add(if ch.kind == nkIdent: ch.ident.s else: nodeText(unit, ch))
    s
  else:
    nodeText(unit, cur)

proc collectCallsWalk(unit: ParsedUnit; n: PNode; enclosing: string;
                      outCalls: var seq[SyntacticCallSite]) =
  if n == nil:
    return
  case n.kind
  of nkImportStmt, nkImportExceptStmt, nkFromStmt, nkIncludeStmt,
      nkExportStmt, nkExportExceptStmt:
    return
  of nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef,
      nkMacroDef, nkTemplateDef, nkConverterDef:
    var name = enclosing
    if n.len > namePos:
      var exp = false
      var nn: PNode = nil
      var pr: seq[string] = @[]
      unwrapNameNode(n[namePos], name, exp, nn, pr)
    for i in 0 ..< n.len:
      if i != namePos:
        collectCallsWalk(unit, n[i], name, outCalls)
    return
  of nkCall, nkCommand:
    if n.len >= 1:
      let callSp = unit.spans.spanOf(n)
      let isCmd = n.kind == nkCommand
      var isUfcs = false
      var recv = ""
      var cNode: PNode = nil
      var cName = ""
      var argStart = 1
      if n[0].kind == nkDotExpr and n[0].len == 2:
        isUfcs = true
        recv = nodeText(unit, n[0][0])
        cName = calleeIdentName(unit, n[0][1], cNode)
      elif n.len >= 2:
        # Detect parser dotExpr UFCS rewrite `x.y[:z](a)` -> nkCall(y[:z], x, a)
        # where the receiver `n[1]` precedes callee `n[0]` in source byte offsets.
        let s0 = unit.spans.spanOf(n[0])
        let s1 = unit.spans.spanOf(n[1])
        if s0.len > 0'u32 and s1.len > 0'u32 and s1.off < s0.off:
          isUfcs = true
          recv = nodeText(unit, n[1])
          cName = calleeIdentName(unit, n[0], cNode)
          argStart = 2
        else:
          cName = calleeIdentName(unit, n[0], cNode)
      else:
        cName = calleeIdentName(unit, n[0], cNode)
      let calleeSp = unit.spans.spanOf(cNode)
      var argSpans: seq[ByteSpan] = @[]
      for i in argStart ..< n.len:
        argSpans.add unit.spans.spanOf(n[i])
      let (line, col) = unit.spans.byteToLineCol(
        if calleeSp.len > 0'u32: calleeSp.off else: callSp.off)
      outCalls.add SyntacticCallSite(
        calleeName: cName,
        receiver: recv,
        isUfcs: isUfcs,
        isCommand: isCmd,
        argCount: argSpans.len,
        callSpan: callSp,
        calleeSpan: calleeSp,
        argSpans: argSpans,
        enclosingDecl: enclosing,
        line: line, col: col
      )
    for ch in n:
      collectCallsWalk(unit, ch, enclosing, outCalls)
    return
  of nkCallStrLit:
    if n.len >= 2:
      let callSp = unit.spans.spanOf(n)
      var cNode: PNode = nil
      let cName = calleeIdentName(unit, n[0], cNode)
      let calleeSp = unit.spans.spanOf(cNode)
      let argSp = unit.spans.spanOf(n[1])
      let (line, col) = unit.spans.byteToLineCol(
        if calleeSp.len > 0'u32: calleeSp.off else: callSp.off)
      outCalls.add SyntacticCallSite(
        calleeName: cName,
        isCallStrLit: true,
        argCount: 1,
        callSpan: callSp,
        calleeSpan: calleeSp,
        argSpans: @[argSp],
        enclosingDecl: enclosing,
        line: line, col: col
      )
    return
  of nkInfix:
    if n.len >= 3:
      let callSp = unit.spans.spanOf(n)
      var cNode: PNode = nil
      let cName = calleeIdentName(unit, n[0], cNode)
      let calleeSp = unit.spans.spanOf(cNode)
      let (line, col) = unit.spans.byteToLineCol(
        if calleeSp.len > 0'u32: calleeSp.off else: callSp.off)
      outCalls.add SyntacticCallSite(
        calleeName: cName,
        isInfix: true,
        argCount: 2,
        callSpan: callSp,
        calleeSpan: calleeSp,
        argSpans: @[unit.spans.spanOf(n[1]), unit.spans.spanOf(n[2])],
        enclosingDecl: enclosing,
        line: line, col: col
      )
    for i in 1 ..< n.len:
      collectCallsWalk(unit, n[i], enclosing, outCalls)
    return
  of nkPrefix:
    if n.len >= 2:
      let callSp = unit.spans.spanOf(n)
      var cNode: PNode = nil
      let cName = calleeIdentName(unit, n[0], cNode)
      let calleeSp = unit.spans.spanOf(cNode)
      let (line, col) = unit.spans.byteToLineCol(
        if calleeSp.len > 0'u32: calleeSp.off else: callSp.off)
      outCalls.add SyntacticCallSite(
        calleeName: cName,
        isPrefix: true,
        argCount: 1,
        callSpan: callSp,
        calleeSpan: calleeSp,
        argSpans: @[unit.spans.spanOf(n[1])],
        enclosingDecl: enclosing,
        line: line, col: col
      )
    for i in 1 ..< n.len:
      collectCallsWalk(unit, n[i], enclosing, outCalls)
    return
  else:
    if n.kind notin nkLiterals + {nkIdent, nkSym, nkCommentStmt, nkEmpty}:
      for ch in n:
        collectCallsWalk(unit, ch, enclosing, outCalls)

proc syntacticCalls*(unit: ParsedUnit): seq[SyntacticCallSite] =
  result = @[]
  if unit.ast == nil:
    return
  collectCallsWalk(unit, unit.ast, "", result)

# =============================================================================
# Layer 4: Warm QuerySession Lifecycle, Preload & Selective Invalidation
# =============================================================================

proc discoverNativeStdlib(): string =
  when not defined(wasi) and not defined(emscripten):
    try:
      let nimExe = os.findExe("nim")
      if nimExe.len > 0:
        let cand = normalizedPath(nimExe.splitPath()[0] / ".." / "lib")
        if fileExists(cand / "system.nim"):
          return cand
        when defined(unix):
          let realCand = normalizedPath(nimExe.expandSymlink.splitPath()[0] / ".." / "lib")
          if fileExists(realCand / "system.nim"):
            return realCand
    except OSError, ValueError:
      discard
    let ctLib = querySetting(libPath)
    if ctLib.len > 0 and fileExists(ctLib / "system.nim"):
      return ctLib
  ""

proc addUniqueSearchPath(conf: ConfigRef; dir: string) =
  if dir.len == 0:
    return
  let d = AbsoluteDir(dir)
  if d notin conf.searchPaths:
    conf.searchPaths.add(d)

proc newQuerySession*(searchPaths: openArray[string];
                      stdlibPath = "";
                      baseProvider: SourceProvider = nil;
                      defines: openArray[string] = []): QuerySession =
  let ov = newOverlayProvider(baseProvider)
  let conf = newConfigRef()
  conf.sourceProvider = ov.provider
  conf.cmd = cmdCheck
  conf.ideActive = true
  conf.m.errorOutputs = {}
  conf.hintProcessingDots = false
  conf.setErrorMaxHighMaybe()
  excl(conf.notes, hintProcessing)
  excl(conf.mainPackageNotes, hintProcessing)
  excl(conf.foreignPackageNotes, hintProcessing)
  incl(conf.globalOptions, optIdeExceptionInlayHints)
  initDefines(conf.symbols)
  defineSymbol(conf.symbols, "nimcheck")
  for def in defines:
    let eq = def.find('=')
    if eq >= 0:
      defineSymbol(conf.symbols, def[0 ..< eq], def[eq + 1 .. ^1])
    elif def.len > 0:
      defineSymbol(conf.symbols, def)

  var resolvedStd = stdlibPath
  if resolvedStd.len == 0 and baseProvider == nil:
    resolvedStd = discoverNativeStdlib()

  for p in searchPaths:
    let cp = ov.canonicalize(AbsoluteFile(p)).string
    addUniqueSearchPath(conf, cp)

  if resolvedStd.len > 0:
    let cstd = ov.canonicalize(AbsoluteFile(resolvedStd)).string
    conf.libpath = AbsoluteDir(cstd)
    addUniqueSearchPath(conf, cstd)
    const subdirs = [
      "pure", "core", "pure/collections", "pure/concurrency",
      "pure/unidecode", "posix", "windows", "impure", "js", "arch",
      "deprecated/core", "deprecated/pure"
    ]
    for sub in subdirs:
      let fullSub = cstd / sub
      if baseProvider != nil:
        addUniqueSearchPath(conf, fullSub)
      else:
        when not defined(wasi) and not defined(emscripten):
          if dirExists(fullSub):
            addUniqueSearchPath(conf, fullSub)
        else:
          addUniqueSearchPath(conf, fullSub)
  elif conf.searchPaths.len > 0 and conf.libpath.isEmpty:
    conf.libpath = conf.searchPaths[0]

  let cache = newIdentCache()
  let graph = newModuleGraph(cache, conf)
  graph.suggestMode = true
  setPipeLinePass(graph, SemPass)
  connectPipelineCallbacks(graph)

  QuerySession(
    conf: conf,
    cache: cache,
    graph: graph,
    overlay: ov,
    stdlibPath: resolvedStd,
    preloadedModules: @[],
    spanCache: initTable[AbsoluteFile, SpanCacheEntry](),
    diagCache: initTable[FileIndex, CheckResult](),
    modDiags: initTable[FileIndex, seq[QueryDiagnostic]](),
    errorModules: initIntSet(),
    loadedConfigDirs: initHashSet[string](),
    loadedConfigFiles: initHashSet[string](),
    closed: false
  )

proc setOverlay*(sess: QuerySession; path: AbsoluteFile; content: string) =
  sess.overlay.setOverlay(path, content)

proc clearOverlay*(sess: QuerySession; path: AbsoluteFile) =
  sess.overlay.clearOverlay(path)

proc clearAllOverlays*(sess: QuerySession) =
  sess.overlay.clearAllOverlays()

proc recordLoadedContentHashes(sess: QuerySession) =
  ## Snapshots content hashes of every loaded module, include file, and
  ## `icFileReads` asset so `syncAndInvalidate` detects any subsequent edit.
  let conf = sess.conf
  let graph = sess.graph
  var pathsToHash = initHashSet[AbsoluteFile]()
  for i in 0 ..< graph.ifaces.len:
    if graph.ifaces[i].module != nil:
      let p = toFullPath(conf, FileIndex(i))
      if p.len > 0 and p != "???":
        pathsToHash.incl(sess.overlay.canonicalize(AbsoluteFile(p)))
  for incFi in graph.inclToMod.keys:
    let p = toFullPath(conf, incFi)
    if p.len > 0 and p != "???":
      pathsToHash.incl(sess.overlay.canonicalize(AbsoluteFile(p)))
  for reads in conf.icFileReads.values:
    for entry in reads:
      if entry[0].len > 0:
        pathsToHash.incl(sess.overlay.canonicalize(AbsoluteFile(entry[0])))
  for canon in pathsToHash:
    var content = ""
    if tryReadSource(sess.overlay, canon, content):
      sess.overlay.contentHashes[canon] = secureHash(content)

proc preloadStdlib*(sess: QuerySession;
                    modules: openArray[string] = ["system"]): seq[string] {.discardable.} =
  ## Pre-compiles `system` and requested stdlib modules into the warm
  ## `ModuleGraph` once so subsequent `checkFile`/`checkProject` calls reuse
  ## them without reparsing or re-semchecking stdlib.
  result = @[]
  if sess == nil or sess.closed:
    return
  let conf = sess.conf
  let graph = sess.graph
  let savedOutputs = conf.m.errorOutputs
  let savedHook = conf.structuredErrorHookEx
  let savedWrite = conf.writelnHook
  let savedErr = conf.errorCounter
  let savedWarn = conf.warnCounter
  let savedHint = conf.hintCounter
  let savedExit = conf.exitcode
  let savedStack = graph.importStack

  conf.m.errorOutputs = {}
  conf.structuredErrorHookEx = nil
  conf.writelnHook = proc(output: string) {.gcsafe.} = discard
  graph.importStack.setLen(0)

  defer:
    conf.m.errorOutputs = savedOutputs
    conf.structuredErrorHookEx = savedHook
    conf.writelnHook = savedWrite
    conf.errorCounter = savedErr
    conf.warnCounter = savedWarn
    conf.hintCounter = savedHint
    conf.exitcode = savedExit
    graph.importStack = savedStack

  if graph.systemModule == nil and not conf.libpath.isEmpty:
    try:
      graph.compilePipelineSystemModule()
    except ERecoverableError, ESuggestDone, ValueError:
      discard
  if graph.systemModule != nil:
    if "system" notin sess.preloadedModules:
      sess.preloadedModules.add("system")

  let sysPath = (conf.libpath / RelativeFile"system.nim").string
  for modSpec in modules:
    let trimmed = modSpec.strip()
    if trimmed.len == 0:
      continue
    if trimmed == "system":
      if graph.systemModule != nil:
        result.add("system")
      continue
    let modPath = findModule(conf, trimmed, sysPath)
    if modPath.isEmpty:
      continue
    let fi = fileInfoIdx(conf, modPath)
    if fi == InvalidFileIdx:
      continue
    let errBefore = conf.errorCounter
    if graph.getModule(fi) == nil:
      try:
        discard graph.compilePipelineModule(fi, {})
      except ERecoverableError, ESuggestDone, ValueError:
        discard
    if graph.getModule(fi) != nil and conf.errorCounter == errBefore:
      result.add(trimmed)
      if trimmed notin sess.preloadedModules:
        sess.preloadedModules.add(trimmed)
    else:
      conf.errorCounter = errBefore

  sess.recordLoadedContentHashes()

proc syncAndInvalidate*(sess: QuerySession): seq[FileIndex] {.discardable.} =
  ## Detects content-hash changes across overlays, deletions, and underlying
  ## storage; propagates changes across `inclToMod`, `conf.icFileReads`, and
  ## transitive reverse `graph.deps` + `graph.importDeps`; and evicts ONLY the
  ## dirty modules via `modulegraphs.invalidateModule` so `system` and
  ## unchanged modules remain warm.
  result = @[]
  if sess == nil or sess.closed:
    return
  let conf = sess.conf
  let graph = sess.graph

  var candidateFis = initIntSet()
  for i in 0 ..< graph.ifaces.len:
    let m = graph.ifaces[i].module
    if m != nil and sfSystemModule notin m.flags:
      candidateFis.incl(i)
  for incFi in graph.inclToMod.keys:
    candidateFis.incl(incFi.int)
  for symFi in graph.suggestSymbols.keys:
    if symFi != conf.m.systemFileIdx:
      candidateFis.incl(symFi.int)
  for ovPath in sess.overlay.overlays.keys:
    var known = false
    let fi = fileInfoIdx(conf, ovPath, known)
    if known and fi != InvalidFileIdx and fi != conf.m.systemFileIdx:
      candidateFis.incl(fi.int)
  for delPath in sess.overlay.deleted:
    var known = false
    let fi = fileInfoIdx(conf, delPath, known)
    if known and fi != InvalidFileIdx and fi != conf.m.systemFileIdx:
      candidateFis.incl(fi.int)

  var dirtySeeds = initIntSet()
  var updatedHashes = initTable[AbsoluteFile, SecureHash]()
  var removedPaths = initHashSet[AbsoluteFile]()

  for fiInt in candidateFis:
    let fi = FileIndex(fiInt)
    let rawPath = toFullPath(conf, fi)
    if rawPath.len == 0 or rawPath == "???":
      continue
    let canon = sess.overlay.canonicalize(AbsoluteFile(rawPath))
    var content = ""
    let existsNow = tryReadSource(sess.overlay, canon, content)
    var changed = false
    if existsNow:
      let curHash = secureHash(content)
      if sess.overlay.contentHashes.hasKey(canon):
        if sess.overlay.contentHashes[canon] != curHash:
          changed = true
      elif graph.cachedFiles.hasKey(rawPath):
        if graph.cachedFiles[rawPath] != $curHash:
          changed = true
      if changed:
        updatedHashes[canon] = curHash
    else:
      if sess.overlay.contentHashes.hasKey(canon) or
          graph.cachedFiles.hasKey(rawPath) or
          graph.getModule(fi) != nil or
          graph.inclToMod.hasKey(fi):
        changed = true
        removedPaths.incl(canon)
    if changed:
      dirtySeeds.incl(fiInt)
      sess.spanCache.del(canon)
      if graph.inclToMod.hasKey(fi):
        dirtySeeds.incl(graph.inclToMod[fi].int)

  # Propagate changes in `conf.icFileReads` (`staticRead` / `include` assets).
  for modIdxInt, reads in conf.icFileReads.pairs:
    for entry in reads:
      let readPath = entry[0]
      let recordedDigest = entry[1]
      if readPath.len == 0:
        continue
      let canon = sess.overlay.canonicalize(AbsoluteFile(readPath))
      var content = ""
      let existsNow = tryReadSource(sess.overlay, canon, content)
      var readChanged = false
      if existsNow:
        let curHash = secureHash(content)
        if sess.overlay.contentHashes.hasKey(canon):
          if sess.overlay.contentHashes[canon] != curHash:
            readChanged = true
        elif recordedDigest.len > 0 and $curHash != recordedDigest:
          readChanged = true
        if readChanged:
          updatedHashes[canon] = curHash
      else:
        readChanged = true
        removedPaths.incl(canon)
      if readChanged:
        dirtySeeds.incl(int(modIdxInt))
        sess.spanCache.del(canon)

  if dirtySeeds.len == 0:
    return

  # Build reverse dependency adjacency from both `graph.deps` and `graph.importDeps`.
  var revDeps = initTable[int, seq[int]]()
  let nMods = graph.ifaces.len
  for importer in 0 ..< nMods:
    if graph.ifaces[importer].module == nil:
      continue
    for dep in 0 ..< nMods:
      if importer != dep and graph.deps.contains((importer shl 15) + dep):
        revDeps.mgetOrPut(dep, @[]).add(importer)
  for importer, deps in graph.importDeps.pairs:
    for dep in deps:
      revDeps.mgetOrPut(dep.int, @[]).add(importer.int)

  # Transitive reverse BFS from dirtySeeds.
  var closure = initIntSet()
  var queue: seq[int] = @[]
  for seed in dirtySeeds:
    if seed notin closure:
      closure.incl(seed)
      queue.add(seed)
  var head = 0
  while head < queue.len:
    let cur = queue[head]
    inc head
    if revDeps.hasKey(cur):
      for dependent in revDeps[cur]:
        if dependent notin closure:
          closure.incl(dependent)
          queue.add(dependent)

  # Evict every module in dirty closure (keeping `system` intact).
  var evictedSet = initIntSet()
  for fiInt in closure:
    let fi = FileIndex(fiInt)
    let m = graph.getModule(fi)
    if m != nil and sfSystemModule in m.flags:
      continue
    # Clear suggestSymbols for any included files owned by this module before
    # invalidateModule removes the inclToMod entries.
    var ownedIncludes: seq[FileIndex] = @[]
    for incFi, ownerFi in graph.inclToMod.pairs:
      if ownerFi == fi:
        ownedIncludes.add(incFi)
    for incFi in ownedIncludes:
      graph.suggestSymbols.del(incFi)
      graph.suggestErrors.del(incFi)
    let evicted = graph.invalidateModule(fi, keepMainModule = false)
    for ev in evicted:
      if ev.int notin evictedSet:
        evictedSet.incl(ev.int)
        result.add(ev)
      conf.icFileReads.del(ev.int32)
      sess.diagCache.del(ev)
      sess.modDiags.del(ev)
      sess.errorModules.excl(ev.int)
    if fi.int notin evictedSet and (graph.suggestSymbols.hasKey(fi) or graph.inclToMod.hasKey(fi)):
      graph.suggestSymbols.del(fi)
      graph.suggestErrors.del(fi)
      sess.modDiags.del(fi)
      sess.errorModules.excl(fi.int)
      evictedSet.incl(fi.int)
      result.add(fi)

  for canon, h in updatedHashes.pairs:
    sess.overlay.contentHashes[canon] = h
  for canon in removedPaths:
    sess.overlay.contentHashes.del(canon)

  if result.len > 0:
    # Any previously-errored module may hold a partial/poisoned iface; evict it
    # cleanly whenever inputs change so it is never treated as already-clean.
    if sess.errorModules.len > 0:
      var errList: seq[FileIndex] = @[]
      for efi in sess.errorModules:
        errList.add(FileIndex(efi))
      sess.errorModules = initIntSet()
      for efi in errList:
        let ev2 = graph.invalidateModule(efi, keepMainModule = false)
        for ev in ev2:
          if ev.int notin evictedSet:
            evictedSet.incl(ev.int)
            result.add(ev)
          conf.icFileReads.del(ev.int32)
          sess.modDiags.del(ev)
        sess.modDiags.del(efi)
        graph.suggestSymbols.del(efi)
        graph.suggestErrors.del(efi)
    sess.diagCache.clear()

template withTempOverlay*(sess: QuerySession; path: AbsoluteFile;
                          content: string; body: untyped) =
  withTempOverlay(sess.overlay, path, content):
    try:
      body
    finally:
      discard sess.syncAndInvalidate()

proc close*(sess: QuerySession) =
  if sess == nil or sess.closed:
    return
  sess.closed = true
  sess.spanCache.clear()
  sess.diagCache.clear()
  sess.modDiags.clear()
  sess.errorModules = initIntSet()
  sess.loadedConfigDirs.clear()
  sess.loadedConfigFiles.clear()
  if sess.conf != nil:
    sess.conf.structuredErrorHook = nil
    sess.conf.structuredErrorHookEx = nil
    sess.conf.writelnHook = nil
    sess.conf.sourceProvider = nil
    sess.conf.resetExpandCapture()
    sess.conf.resetQueryType()
  if sess.overlay != nil:
    sess.overlay.close()
  sess.graph = nil
  sess.conf = nil
  sess.cache = nil
  sess.overlay = nil

# =============================================================================
# Layer 2: Structured Diagnostics (`checkFile`, `checkProject`)
# =============================================================================

proc notesFingerprint(conf: ConfigRef): NotesFingerprint {.inline.} =
  (notes: conf.notes, mainNotes: conf.mainPackageNotes, warnAsErr: conf.warningAsErrors)

proc loadProjectConfigs(sess: QuerySession; entryFile: AbsoluteFile): bool =
  ## Discovers and applies ancestor `nim.cfg` / `config.nims` (and project-local
  ## `<entry>.nim.cfg` / `<entry>.nims`) once per directory so `--path`,
  ## `--experimental:...`, and `-d:...` settings in real Nim projects are honored.
  ## Returns true if any new config file was loaded.
  result = false
  if entryFile.isEmpty:
    return
  let conf = sess.conf
  let entryDir = parentDir(entryFile.string)
  if entryDir.len == 0:
    return

  # Walk upward from entryDir (stopping at repo/package boundary or max 8 levels)
  var dirs: seq[string] = @[]
  var cur = entryDir
  for _ in 0 ..< 8:
    if cur.len == 0 or cur == "/" or cur == ".":
      break
    dirs.add(cur)
    when not defined(wasi) and not defined(emscripten):
      if dirExists(cur / ".git"):
        break
    let par = parentDir(cur)
    if par == cur:
      break
    cur = par
  dirs.reverse()

  let savedOutputs = conf.m.errorOutputs
  let savedHook = conf.structuredErrorHookEx
  let savedWrite = conf.writelnHook
  let savedCmd = conf.cmd
  let savedGC = conf.selectedGC
  let savedGlobalOpts = conf.globalOptions
  let savedConfigDir = conf.currentConfigDir
  conf.m.errorOutputs = {}
  conf.structuredErrorHookEx = nil
  conf.writelnHook = proc(output: string) {.gcsafe.} = discard

  defer:
    conf.m.errorOutputs = savedOutputs
    conf.structuredErrorHookEx = savedHook
    conf.writelnHook = savedWrite
    conf.cmd = savedCmd
    conf.selectedGC = savedGC
    conf.globalOptions = savedGlobalOpts
    conf.currentConfigDir = savedConfigDir

  proc applyNimCfg(cfgPath: string): bool =
    when not defined(wasi) and not defined(emscripten):
      if cfgPath in sess.loadedConfigFiles:
        return false
      var content = ""
      if not tryReadSource(sess.overlay, AbsoluteFile(cfgPath), content):
        return false
      sess.loadedConfigFiles.incl(cfgPath)
      conf.currentConfigDir = parentDir(cfgPath)
      setConfigVar(conf, "selfDir", conf.currentConfigDir)
      try:
        discard nimconf.readConfigFile(AbsoluteFile(cfgPath), sess.cache, conf)
        return true
      except CatchableError:
        return false
    else:
      return false

  proc applyConfigNims(nimsPath: string): bool =
    when not defined(wasi) and not defined(emscripten):
      if nimsPath in sess.loadedConfigFiles:
        return false
      var content = ""
      if not tryReadSource(sess.overlay, AbsoluteFile(nimsPath), content):
        return false
      sess.loadedConfigFiles.incl(nimsPath)
      conf.currentConfigDir = parentDir(nimsPath)
      setConfigVar(conf, "selfDir", conf.currentConfigDir)
      try:
        let s = llStreamOpen(content)
        if s != nil:
          runNimScript(sess.cache, AbsoluteFile(nimsPath), sess.graph.idgen, freshDefines = false, conf, s)
          return true
      except CatchableError:
        return false
    return false

  for d in dirs:
    if d notin sess.loadedConfigDirs:
      sess.loadedConfigDirs.incl(d)
      if applyNimCfg(d / "nim.cfg"):
        result = true
      if applyConfigNims(d / "config.nims"):
        result = true

  let projCfg = changeFileExt(entryFile.string, "nim.cfg")
  if projCfg != entryFile.string and applyNimCfg(projCfg):
    result = true
  let projNims = changeFileExt(entryFile.string, "nims")
  if projNims != entryFile.string and applyConfigNims(projNims):
    result = true

proc reachableModules(graph: ModuleGraph; entryIdx: FileIndex): IntSet =
  result = initIntSet()
  if entryIdx == InvalidFileIdx:
    return
  var queue = @[entryIdx.int]
  result.incl(entryIdx.int)
  let nMods = graph.ifaces.len
  var head = 0
  while head < queue.len:
    let cur = queue[head]
    inc head
    for dep in 0 ..< nMods:
      if dep != cur and dep notin result and graph.ifaces[dep].module != nil and
          graph.deps.contains((cur shl 15) + dep):
        result.incl(dep)
        queue.add(dep)
    if graph.importDeps.hasKey(FileIndex(cur)):
      for dep in graph.importDeps[FileIndex(cur)]:
        if dep.int notin result:
          result.incl(dep.int)
          queue.add(dep.int)

proc runCheckPass(sess: QuerySession; entryFile: AbsoluteFile;
                  forceRecompileEntry = false): CheckResult =
  let t0 = nowMs()
  let canonEntry = sess.overlay.canonicalize(entryFile)
  let conf = sess.conf
  let graph = sess.graph

  let cfgLoaded = loadProjectConfigs(sess, canonEntry)
  let evicted = sess.syncAndInvalidate()

  let fp = notesFingerprint(conf)
  let notesChanged = cfgLoaded or (sess.hasNotesFp and fp != sess.lastNotesFp)
  sess.lastNotesFp = fp
  sess.hasNotesFp = true

  let entryIdx = fileInfoIdx(conf, canonEntry)
  if notesChanged or forceRecompileEntry:
    if entryIdx != InvalidFileIdx:
      discard graph.invalidateModule(entryIdx, keepMainModule = false)
      conf.icFileReads.del(entryIdx.int32)
      sess.modDiags.del(entryIdx)
      sess.errorModules.excl(entryIdx.int)
    if cfgLoaded:
      # New project config (e.g. --path or --experimental) may change imports/sem
      # of previously loaded user modules; evict non-system modules cleanly.
      for i in 0 ..< graph.ifaces.len:
        let m = graph.ifaces[i].module
        if m != nil and sfSystemModule notin m.flags:
          discard graph.invalidateModule(FileIndex(i), keepMainModule = false)
          sess.modDiags.del(FileIndex(i))
      sess.errorModules = initIntSet()
    sess.diagCache.clear()

  # Deterministic cache hit: if inputs/configs/notes did not change and we have
  # a cached CheckResult for this entry, return it directly — even when the
  # previous pass had errors (preventing false-green partial recompiles).
  if not forceRecompileEntry and not notesChanged and evicted.len == 0 and
      sess.diagCache.hasKey(entryIdx):
    result = sess.diagCache[entryIdx]
    result.recompiledModules = 0
    result.elapsedMs = nowMs() - t0
    return

  # If we are about to compile an uncached entry and any modules had errors in
  # a prior pass, evict them so no half-compiled errored module is skipped.
  if sess.errorModules.len > 0:
    var errList: seq[FileIndex] = @[]
    for efi in sess.errorModules:
      errList.add(FileIndex(efi))
    sess.errorModules = initIntSet()
    for efi in errList:
      discard graph.invalidateModule(efi, keepMainModule = false)
      conf.icFileReads.del(efi.int32)
      sess.modDiags.del(efi)
      graph.suggestSymbols.del(efi)
      graph.suggestErrors.del(efi)

  var loadedBefore = initIntSet()
  for i in 0 ..< graph.ifaces.len:
    if graph.ifaces[i].module != nil:
      loadedBefore.incl(i)

  conf.setFromProjectName(canonEntry.string)
  conf.projectMainIdx = entryIdx
  conf.projectMainIdx2 = entryIdx
  conf.cmd = cmdCheck
  conf.ideActive = true
  conf.m.errorOutputs = {}
  conf.errorCounter = 0
  conf.warnCounter = 0
  conf.hintCounter = 0
  conf.exitcode = 0
  conf.m.lastError = unknownLineInfo
  conf.m.msgContext.setLen(0)

  let savedStack = graph.importStack
  graph.importStack.setLen(0)

  var diags: seq[QueryDiagnostic] = @[]
  var stdoutCap: seq[string] = @[]

  conf.writelnHook = proc(output: string) {.gcsafe.} =
    stdoutCap.add(output)
  conf.structuredErrorHookEx = proc(c: ConfigRef; info: TLineInfo;
                                    msgKind: TMsgKind; msg: string;
                                    severity: Severity) {.gcsafe.} =
    let hcode =
      if msgKind in warnMin..hintMax and msgKind != hintUserRaw: $msgKind
      else: ""
    let isWae = (msgKind in warnMin..hintMax) and (msgKind in c.warningAsErrors)
    diags.add QueryDiagnostic(
      severity: mapSeverity(severity),
      msgKind: msgKind,
      hintCode: hcode,
      isWarningAsError: isWae,
      file: if info.fileIndex != InvalidFileIdx: AbsoluteFile(toFullPath(c, info)) else: canonEntry,
      line: toLinenumber(info),
      col: toColumn(info),
      startByte: -1,
      endByte: -1,
      msg: msg,
      context: collectMsgContext(c)
    )

  defer:
    conf.structuredErrorHookEx = nil
    conf.writelnHook = nil
    graph.importStack = savedStack

  try:
    setPipeLinePass(graph, SemPass)
    compilePipelineProject(graph, entryIdx)
  except ERecoverableError, ESuggestDone, ValueError:
    discard

  sess.recordLoadedContentHashes()

  var recompiled = 0
  var newlyCompiledFis = initIntSet()
  for i in 0 ..< graph.ifaces.len:
    if graph.ifaces[i].module != nil and i notin loadedBefore:
      inc recompiled
      newlyCompiledFis.incl(i)
  if entryIdx != InvalidFileIdx:
    newlyCompiledFis.incl(entryIdx.int)

  # Decorate every newly emitted diagnostic with exact ByteSpan from SpanIndex.
  var byFile = initTable[FileIndex, seq[QueryDiagnostic]]()
  var erroredInPass = initIntSet()
  for i in 0 ..< diags.len:
    var u = ParsedUnit()
    if diags[i].file.string.len > 0 and diags[i].file.string != "???" and
        getOrParseSpans(sess, diags[i].file, u):
      fillDiagByteRange(diags[i], u.spans)
    let dfi =
      if diags[i].file.string.len > 0 and diags[i].file.string != "???":
        fileInfoIdx(conf, sess.overlay.canonicalize(diags[i].file))
      else:
        entryIdx
    if dfi != InvalidFileIdx:
      byFile.mgetOrPut(dfi, @[]).add(diags[i])
      if diags[i].severity == qsError:
        erroredInPass.incl(dfi.int)

  # Refresh per-module diagnostic cache for modules compiled in this pass.
  for fiInt in newlyCompiledFis:
    let fi = FileIndex(fiInt)
    if byFile.hasKey(fi):
      sess.modDiags[fi] = byFile[fi]
    else:
      sess.modDiags[fi] = @[]
    if fiInt in erroredInPass:
      sess.errorModules.incl(fiInt)
    else:
      sess.errorModules.excl(fiInt)
  for fi, list in byFile.pairs:
    if fi.int notin newlyCompiledFis:
      sess.modDiags[fi] = list
      if fi.int in erroredInPass:
        sess.errorModules.incl(fi.int)

  # Merge cached diagnostics from warm reachable modules that were NOT recompiled
  # in this pass so warnings (e.g. UnusedImport) stay deterministic across warm checks.
  let reach = reachableModules(graph, entryIdx)
  var seenDiag = initHashSet[(string, int, int, int, string)]()
  for d in diags:
    seenDiag.incl((d.file.string, d.line, d.col, ord(d.msgKind), d.msg))
  for fiInt in reach:
    if fiInt in newlyCompiledFis:
      continue
    let fi = FileIndex(fiInt)
    if sess.modDiags.hasKey(fi):
      for d in sess.modDiags[fi]:
        let key = (d.file.string, d.line, d.col, ord(d.msgKind), d.msg)
        if key notin seenDiag:
          seenDiag.incl(key)
          diags.add(d)

  var errors: seq[QueryDiagnostic] = @[]
  var warnings: seq[QueryDiagnostic] = @[]
  var hints: seq[QueryDiagnostic] = @[]
  for d in diags:
    case d.severity
    of qsError: errors.add(d)
    of qsWarning: warnings.add(d)
    of qsHint: hints.add(d)

  if errors.len > 0 and entryIdx != InvalidFileIdx:
    sess.errorModules.incl(entryIdx.int)

  result = CheckResult(
    ok: errors.len == 0,
    entryFile: canonEntry,
    diagnostics: diags,
    errors: errors,
    warnings: warnings,
    hints: hints,
    capturedStdout: stdoutCap,
    elapsedMs: nowMs() - t0,
    recompiledModules: recompiled
  )
  sess.diagCache[entryIdx] = result

proc checkProject*(sess: QuerySession; entryFile: AbsoluteFile): CheckResult =
  ## Incrementally checks `entryFile` and its import graph using warm cached
  ## modules and active overlays. Suppresses all stdout/stderr.
  runCheckPass(sess, entryFile, forceRecompileEntry = false)

proc checkFile*(sess: QuerySession; file: AbsoluteFile): CheckResult =
  ## Incrementally checks `file` (single-file entry) using warm cached modules
  ## and active overlays. Suppresses all stdout/stderr.
  runCheckPass(sess, file, forceRecompileEntry = false)

# =============================================================================
# Layer 3: Semantic & Macro Queries
# =============================================================================

proc snapLineColToToken(sess: QuerySession; file: AbsoluteFile;
                        line, col: int): tuple[line, col: int] =
  result = (line, col)
  var u = ParsedUnit()
  if getOrParseSpans(sess, file, u):
    let tid = u.spans.tokenAtLineCol(line, col)
    if tid.isValid:
      let sp = u.spans.token(tid).span
      result = u.spans.byteToLineCol(sp.off)

proc findSymAt(sess: QuerySession; file: AbsoluteFile; fileIdx: FileIndex;
               line, col: int; preferGenericInst: bool): Option[SymInfoPair] =
  if not sess.graph.suggestSymbols.hasKey(fileIdx):
    return none(SymInfoPair)
  let db = addr sess.graph.suggestSymbols[fileIdx]
  if db.sym.len == 0:
    return none(SymInfoPair)

  template tryExact(l, c: int; genFlag: bool): Option[SymInfoPair] =
    block:
      var res = none(SymInfoPair)
      let li = TLineInfo(line: uint16(l), col: int16(c), fileIndex: fileIdx)
      let idx = db[].findSymInfoIndex(li, genFlag)
      if idx >= 0:
        res = some(db[].getSymInfoPair(idx))
      res

  # 1. Try exact (line, col).
  if preferGenericInst:
    let r = tryExact(line, col, true)
    if r.isSome: return r
  let r0 = tryExact(line, col, false)
  if r0.isSome: return r0

  # 2. Snap to token start via SpanIndex (allows cursor anywhere inside ident).
  let snapped = snapLineColToToken(sess, file, line, col)
  if snapped != (line, col):
    if preferGenericInst:
      let r = tryExact(snapped.line, snapped.col, true)
      if r.isSome: return r
    let r1 = tryExact(snapped.line, snapped.col, false)
    if r1.isSome: return r1

  # 3. Fallback: scan entries on the same line whose identifier span covers `col`.
  var bestIdx = -1
  var bestDist = high(int)
  var bestGenMatch = false
  for i in 0 ..< db.lineInfo.len:
    if int(db.lineInfo[i].line) != line:
      continue
    let sym = db.sym[i]
    if sym == nil:
      continue
    let scol = int(db.lineInfo[i].col)
    let slen = max(sym.name.s.len, 1)
    if col >= scol and col < scol + slen:
      let dist = col - scol
      let isGen = db.trackCaughtExceptions and db.isGenericInstance[i]
      let genMatch = (isGen == preferGenericInst)
      if bestIdx < 0 or (genMatch and not bestGenMatch) or
          (genMatch == bestGenMatch and dist < bestDist):
        bestIdx = i
        bestDist = dist
        bestGenMatch = genMatch
  if bestIdx >= 0:
    return some(db[].getSymInfoPair(bestIdx))
  none(SymInfoPair)

proc qualifiedSymName(s: PSym): string =
  if s == nil:
    return ""
  var parts: seq[string] = @[s.name.s]
  var ow = s.owner
  while ow != nil and ow.kind != skPackage:
    if ow.name != nil and ow.name.s.len > 0:
      parts.add(ow.name.s)
    ow = ow.owner
  parts.reverse()
  parts.join(".")

proc extractSymDoc(sess: QuerySession; s: PSym): string =
  if s == nil:
    return ""
  if s.ast != nil:
    if s.ast.comment.len > 0:
      return s.ast.comment.strip()
    if s.kind in routineKinds and s.ast.len > bodyPos and s.ast[bodyPos] != nil:
      let body = s.ast[bodyPos]
      if body.kind == nkStmtList and body.len > 0 and body[0].kind == nkCommentStmt and
          body[0].comment.len > 0:
        return body[0].comment.strip()
  # Fallback: extract doc comment from parsed outline at `s.info`.
  if s.info.fileIndex != InvalidFileIdx:
    let f = AbsoluteFile(toFullPath(sess.conf, s.info))
    var u = ParsedUnit()
    if getOrParseSpans(sess, f, u):
      let c = sess.overlay.canonicalize(f)
      if sess.spanCache.hasKey(c):
        if not sess.spanCache[c].hasOutline:
          sess.spanCache[c].outlineItems = outline(u)
          sess.spanCache[c].hasOutline = true
        let targetLine = toLinenumber(s.info)
        for it in sess.spanCache[c].outlineItems:
          if it.startLine == targetLine and nimIdentEq(it.name, s.name.s):
            return it.docComment
  ""

proc findEnclosingDeclName(sess: QuerySession; file: AbsoluteFile; byteOff: uint32): string =
  let c = sess.overlay.canonicalize(file)
  var u = ParsedUnit()
  if not getOrParseSpans(sess, c, u):
    return ""
  if not sess.spanCache[c].hasOutline:
    sess.spanCache[c].outlineItems = outline(u)
    sess.spanCache[c].hasOutline = true
  proc search(items: seq[OutlineItem]; off: uint32): string =
    for it in items:
      if it.declSpan.len > 0'u32 and off >= it.declSpan.off and off < it.declSpan.endOff:
        let inner = search(it.children, off)
        if inner.len > 0:
          return inner
        if it.name.len > 0:
          return it.name
    ""
  search(sess.spanCache[c].outlineItems, byteOff)

proc buildSymbolHit(sess: QuerySession; s: PSym; info: TLineInfo;
                    isDef: bool): SymbolHit =
  let filePath = AbsoluteFile(toFullPath(sess.conf, info))
  let line = toLinenumber(info)
  let col = toColumn(info)
  var sp = ByteSpan()
  var isMacroExp = false
  var u = ParsedUnit()
  if filePath.string.len > 0 and filePath.string != "???" and
      getOrParseSpans(sess, filePath, u):
    let tid = u.spans.tokenAtLineCol(line, max(col, 0))
    if tid.isValid:
      sp = u.spans.token(tid).span
      let tokTxt = slice(u.source, sp).strip(chars = {'`'})
      if tokTxt.len > 0 and s.name.s.len > 0 and not nimIdentEq(tokTxt, s.name.s):
        isMacroExp = true
    else:
      let off = u.spans.lineColToByte(line, max(col, 0))
      sp = ByteSpan(off: off, len: 0'u32)
  let sig =
    if s.typ != nil: typeToString(s.typ, preferInferredEffects)
    else: ""
  let enc =
    if sp.len > 0'u32 or sp.off > 0'u32: findEnclosingDeclName(sess, filePath, sp.off)
    else: ""
  SymbolHit(
    symbolId: s.name.s & "." & $s.itemId.module & "." & $s.itemId.item,
    name: s.name.s,
    qualifiedName: qualifiedSymName(s),
    symKind: s.kind,
    signature: sig,
    doc: extractSymDoc(sess, s),
    file: filePath,
    line: line,
    col: col,
    span: sp,
    isDef: isDef,
    isMacroExpanded: isMacroExp,
    enclosingDecl: enc
  )

proc defAt*(sess: QuerySession; entryFile, file: AbsoluteFile;
            line, col: int): Option[SymbolHit] =
  ## Resolves the symbol at `(file, line, col)` and returns its definition.
  discard sess.checkProject(entryFile)
  let canonFile = sess.overlay.canonicalize(file)
  let fileIdx = fileInfoIdx(sess.conf, canonFile)
  let pairOpt = findSymAt(sess, canonFile, fileIdx, line, col, preferGenericInst = false)
  if pairOpt.isNone:
    return none(SymbolHit)
  let sym = pairOpt.get.sym
  if sym == nil:
    return none(SymbolHit)
  let defInfo =
    if sym.kind == skModule:
      TLineInfo(line: 1'u16, col: 0'i16, fileIndex: sym.fileIdx)
    else:
      sym.info
  some(buildSymbolHit(sess, sym, defInfo, isDef = true))

proc usesAt*(sess: QuerySession; entryFile, file: AbsoluteFile;
             line, col: int; includeDef = false): seq[SymbolHit] =
  ## Finds all references to the exact symbol (overload-aware via `ItemId`) at
  ## `(file, line, col)` across the checked project graph.
  result = @[]
  discard sess.checkProject(entryFile)
  let canonFile = sess.overlay.canonicalize(file)
  let fileIdx = fileInfoIdx(sess.conf, canonFile)
  let pairOpt = findSymAt(sess, canonFile, fileIdx, line, col, preferGenericInst = false)
  if pairOpt.isNone:
    return
  let targetSym = pairOpt.get.sym
  if targetSym == nil:
    return
  let targetId = targetSym.itemId
  let isLocalSym =
    targetSym.owner != nil and targetSym.owner.kind != skModule and
    targetSym.kind in {skVar, skLet, skParam, skForVar, skResult, skTemp, skGenericParam}

  var seen = initHashSet[(int32, int, int)]()
  var defAdded = false
  let defKey = (targetSym.info.fileIndex.int32, toLinenumber(targetSym.info), toColumn(targetSym.info))

  for fIdx, db in sess.graph.suggestSymbols.pairs:
    if isLocalSym and fIdx != targetSym.info.fileIndex and fIdx != fileIdx:
      continue
    if fIdx == sess.conf.m.systemFileIdx and targetSym.info.fileIndex != sess.conf.m.systemFileIdx:
      continue
    for i in 0 ..< db.sym.len:
      let s = db.sym[i]
      if s == nil or s.itemId != targetId:
        continue
      if db.trackCaughtExceptions and db.isGenericInstance[i] and
          sfFromGeneric notin targetSym.flags:
        continue
      let li = TLineInfo(line: db.lineInfo[i].line, col: db.lineInfo[i].col, fileIndex: fIdx)
      let key = (fIdx.int32, int(li.line), int(li.col))
      let isDefSite = db.isDecl[i] or (key == defKey)
      if isDefSite:
        if not includeDef:
          continue
        defAdded = true
      if key in seen:
        continue
      seen.incl(key)
      result.add(buildSymbolHit(sess, targetSym, li, isDef = isDefSite))

  if includeDef and not defAdded and targetSym.info.fileIndex != InvalidFileIdx:
    if defKey notin seen:
      result.add(buildSymbolHit(sess, targetSym, targetSym.info, isDef = true))

  result.sort(proc(a, b: SymbolHit): int =
    result = cmp(a.file.string, b.file.string)
    if result == 0: result = cmp(a.line, b.line)
    if result == 0: result = cmp(a.col, b.col)
  )

proc collectTypeFields(t: PType; outFields: var seq[tuple[name, typ: string]]) =
  if t == nil:
    return
  let baseObj = t.skipTypes(skipPtrs + abstractInst + abstractRange)
  if baseObj.kind == tyObject and baseObj.n != nil:
    proc walkRec(rec: PNode; dst: var seq[tuple[name, typ: string]]) =
      if rec == nil: return
      case rec.kind
      of nkRecList:
        for ch in rec: walkRec(ch, dst)
      of nkRecCase:
        if rec.len > 0:
          walkRec(rec[0], dst)
          for i in 1 ..< rec.len:
            if rec[i].len > 0:
              walkRec(rec[i][^1], dst)
      of nkSym:
        if rec.sym != nil:
          dst.add (rec.sym.name.s, typeToString(rec.sym.typ, preferMixed))
      else: discard
    walkRec(baseObj.n, outFields)
  elif baseObj.kind == tyTuple:
    for i in 0 ..< baseObj.len:
      if baseObj.n != nil and i < baseObj.n.len and baseObj.n[i].kind == nkSym:
        outFields.add (baseObj.n[i].sym.name.s, typeToString(baseObj[i], preferMixed))
      else:
        outFields.add ("Field" & $i, typeToString(baseObj[i], preferMixed))

proc typeAt*(sess: QuerySession; entryFile, file: AbsoluteFile;
             line, col: int): Option[TypeQueryResult] =
  ## Queries the resolved type of the symbol or expression at `(file, line, col)`.
  ## Fast-paths via `graph.suggestSymbols` (preferring concrete generic
  ## instantiations) and falls back to targeted expression-type capture via
  ## `conf.queryTypeActive` for unnamed expressions and literals.
  discard sess.checkProject(entryFile)
  let canonFile = sess.overlay.canonicalize(file)
  let fileIdx = fileInfoIdx(sess.conf, canonFile)

  # Tier 1: Warm symbol lookup (prefers concrete generic instantiations).
  # For operator symbols (e.g. `+` in `a + b`), prefer Tier 2 expression-type
  # capture so the infix/prefix expression's result type is returned first,
  # falling back to Tier 1 only if Tier 2 does not capture an expression.
  let pairOpt = findSymAt(sess, canonFile, fileIdx, line, col, preferGenericInst = true)
  var fallbackSymRes = none(TypeQueryResult)
  if pairOpt.isSome:
    let pair = pairOpt.get
    let sym = pair.sym
    if sym != nil and sym.typ != nil and sym.typ.kind notin {tyError, tyNone, tyEmpty} and
        sym.kind notin {skMacro, skTemplate, skModule}:
      let isOpRoutine = sym.kind in routineKinds and sym.name.s.len > 0 and
        sym.name.s[0] in OpChars
      let t = sym.typ
      let resolved = t.skipTypes(abstractRange)
      var fields: seq[tuple[name, typ: string]] = @[]
      collectTypeFields(t, fields)
      let defSym =
        if t.sym != nil: t.sym
        elif resolved.sym != nil: resolved.sym
        else: sym
      var exprText = sym.name.s
      var u = ParsedUnit()
      if getOrParseSpans(sess, canonFile, u):
        let tid = u.spans.tokenAtLineCol(line, max(col, 0))
        if tid.isValid:
          exprText = slice(u.source, u.spans.token(tid).span)
      let isGenInst = pair.isGenericInstance or t.kind == tyGenericInst or
        sfFromGeneric in sym.flags
      let symRes = some(TypeQueryResult(
        found: true,
        exprText: exprText,
        displayType: typeToString(t, preferMixed),
        resolvedType: typeToString(resolved, preferResolved),
        typeKind: resolved.kind,
        fields: fields,
        defFile: if defSym != nil and defSym.info.fileIndex != InvalidFileIdx:
                   AbsoluteFile(toFullPath(sess.conf, defSym.info))
                 else: AbsoluteFile(""),
        defLine: if defSym != nil: toLinenumber(defSym.info) else: 0,
        defCol: if defSym != nil: toColumn(defSym.info) else: 0,
        isGenericInst: isGenInst
      ))
      if not isOpRoutine:
        return symRes
      fallbackSymRes = symRes

  # Tier 2: Targeted single-module expression-type capture via `queryTypeActive`.
  let snapped = snapLineColToToken(sess, canonFile, line, col)
  sess.conf.resetQueryType()
  sess.conf.queryTypeActive = true
  sess.conf.queryTypeTarget = TLineInfo(
    line: uint16(snapped.line),
    col: int16(snapped.col),
    fileIndex: fileIdx
  )
  defer:
    sess.conf.queryTypeActive = false

  if fileIdx != InvalidFileIdx:
    discard sess.graph.invalidateModule(fileIdx, keepMainModule = false)
    sess.conf.icFileReads.del(fileIdx.int32)
    sess.diagCache.clear()
  discard runCheckPass(sess, entryFile, forceRecompileEntry = (fileIdx == fileInfoIdx(sess.conf, sess.overlay.canonicalize(entryFile))))

  if not sess.conf.queryTypeFound:
    return fallbackSymRes

  var tk = tyNone
  try:
    tk = parseEnum[TTypeKind](sess.conf.queryTypeKind)
  except ValueError:
    tk = tyNone

  some(TypeQueryResult(
    found: true,
    exprText: sess.conf.queryTypeExpr,
    displayType: sess.conf.queryTypeDisplay,
    resolvedType: sess.conf.queryTypeResolved,
    typeKind: tk,
    fields: sess.conf.queryTypeFields,
    defFile: if sess.conf.queryTypeDefFileIdx != InvalidFileIdx:
               AbsoluteFile(toFullPath(sess.conf, sess.conf.queryTypeDefFileIdx))
             else: AbsoluteFile(""),
    defLine: sess.conf.queryTypeDefLine,
    defCol: sess.conf.queryTypeDefCol,
    isGenericInst: sess.conf.queryTypeIsGenericInst
  ))

proc collectEffectNames(node: PNode; dst: var seq[string]) =
  if node == nil or node.kind == nkEmpty:
    return
  if node.kind in {nkArgList, nkBracket}:
    for e in node:
      let name =
        if e.typ != nil: typeToString(e.typ.skipTypes(skipPtrs))
        else: renderTree(e, {renderNoComments})
      if name.len > 0 and name notin dst:
        dst.add(name)
  else:
    let name =
      if node.typ != nil: typeToString(node.typ.skipTypes(skipPtrs))
      else: renderTree(node, {renderNoComments})
    if name.len > 0 and name notin dst:
      dst.add(name)

proc collectContractExprs(node: PNode; dst: var seq[string]) =
  if node == nil or node.kind == nkEmpty:
    return
  if node.kind in {nkArgList, nkBracket}:
    for e in node:
      let s = renderTree(e, {renderNoComments}).strip()
      if s.len > 0 and s notin dst:
        dst.add(s)
  else:
    let s = renderTree(node, {renderNoComments}).strip()
    if s.len > 0 and s notin dst:
      dst.add(s)

proc effectsAt*(sess: QuerySession; entryFile, file: AbsoluteFile;
                line, col: int): Option[EffectSummary] =
  ## Extracts inferred and declared `raises`, `tags`, `forbids`, `requires`,
  ## `ensures`, `gcsafe`, `noSideEffect`, `sideEffect`, and `effectsDelayed`
  ## for the routine at `(file, line, col)` (resolving concrete generic
  ## instantiations at call sites).
  discard sess.checkProject(entryFile)
  let canonFile = sess.overlay.canonicalize(file)
  let fileIdx = fileInfoIdx(sess.conf, canonFile)
  let pairOpt = findSymAt(sess, canonFile, fileIdx, line, col, preferGenericInst = true)
  if pairOpt.isNone:
    return none(EffectSummary)
  let sym = pairOpt.get.sym
  if sym == nil or sym.typ == nil:
    return none(EffectSummary)

  var res = EffectSummary(
    found: true,
    symName: sym.name.s,
    symKind: sym.kind,
    signature: typeToString(sym.typ, preferInferredEffects),
    isGcSafe: (tfGcSafe in sym.typ.flags) or (sfThread in sym.flags) or
              (tfNoSideEffect in sym.typ.flags) or (sfNoSideEffect in sym.flags),
    isNoSideEffect: (tfNoSideEffect in sym.typ.flags) or (sfNoSideEffect in sym.flags) or
                    (sym.kind == skFunc),
    hasSideEffect: sfSideEffect in sym.flags,
    effectsDelayed: (sfEffectsDelayed in sym.flags) or
                    (sym.kind in routineKinds and isGenericRoutine(sym))
  )

  if sym.typ.n != nil and sym.typ.n.len > 0:
    let eff = sym.typ.n[0]
    if eff != nil and eff.kind == nkEffectList and eff.len >= effectListLen:
      let excNode = eff[exceptionEffects]
      if excNode != nil and excNode.kind != nkEmpty:
        res.raisesKnown = true
        collectEffectNames(excNode, res.raises)
      elif sfNeverRaises in sym.flags:
        res.raisesKnown = true

      let tagsNode = eff[tagEffects]
      if tagsNode != nil and tagsNode.kind != nkEmpty:
        res.tagsKnown = true
        collectEffectNames(tagsNode, res.tags)

      let forbNode = eff[forbiddenEffects]
      if forbNode != nil and forbNode.kind != nkEmpty:
        collectEffectNames(forbNode, res.forbids)

      let reqNode = eff[requiresEffects]
      if reqNode != nil and reqNode.kind != nkEmpty:
        collectContractExprs(reqNode, res.requires)

      let ensNode = eff[ensuresEffects]
      if ensNode != nil and ensNode.kind != nkEmpty:
        collectContractExprs(ensNode, res.ensures)
  elif sfNeverRaises in sym.flags:
    res.raisesKnown = true

  some(res)

proc expandMacroAt*(sess: QuerySession; entryFile, file: AbsoluteFile;
                    line, col: int; levels = 1): Option[MacroExpansionResult] =
  ## Captures non-aborting macro/template/pragma expansion at `(file, line, col)`
  ## across all Nim surface syntax forms (ordinary calls, command syntax, UFCS
  ## dot-calls, infix/prefix operators, zero-arg templates, `nkCallStrLit`, and
  ## macro/user pragmas). `levels = 1` captures one step; `levels <= 0` captures
  ## full expansion. Preserves warm `ModuleGraph` integrity.
  discard sess.syncAndInvalidate()
  let canonEntry = sess.overlay.canonicalize(entryFile)
  let canonFile = sess.overlay.canonicalize(file)
  let fileIdx = fileInfoIdx(sess.conf, canonFile)
  let snapped = snapLineColToToken(sess, canonFile, line, col)

  sess.conf.resetExpandCapture()
  sess.conf.expandCaptureActive = true
  sess.conf.expandCaptureTarget = TLineInfo(
    line: uint16(snapped.line),
    col: int16(snapped.col),
    fileIndex: fileIdx
  )
  sess.conf.expandCaptureMaxLevels = levels
  defer:
    sess.conf.expandCaptureActive = false

  if fileIdx != InvalidFileIdx:
    discard sess.graph.invalidateModule(fileIdx, keepMainModule = false)
    sess.conf.icFileReads.del(fileIdx.int32)
    sess.diagCache.clear()
  discard runCheckPass(sess, canonEntry,
    forceRecompileEntry = (fileIdx == fileInfoIdx(sess.conf, canonEntry)))

  if not sess.conf.expandCaptureMatched:
    return none(MacroExpansionResult)

  var steps: seq[MacroExpansionStep] = @[]
  for st in sess.conf.expandCaptureSteps:
    steps.add MacroExpansionStep(
      callee: st.callee,
      symKind: st.symKind,
      beforeCode: st.beforeCode,
      afterCode: st.afterCode,
      line: st.line,
      col: st.col,
      depth: st.depth
    )

  var sp = ByteSpan()
  var u = ParsedUnit()
  if getOrParseSpans(sess, canonFile, u):
    # Prefer matching syntactic call span covering the captured location; else token span.
    let capLine = if sess.conf.expandCaptureLine > 0: sess.conf.expandCaptureLine else: snapped.line
    let capCol = if sess.conf.expandCaptureCol >= 0: sess.conf.expandCaptureCol else: snapped.col
    let calls = syntacticCalls(u)
    var bestLen = high(uint32)
    let off = u.spans.lineColToByte(capLine, max(capCol, 0))
    for cs in calls:
      if cs.callSpan.len > 0'u32 and off >= cs.callSpan.off and off < cs.callSpan.endOff and
          nimIdentEq(cs.calleeName, sess.conf.expandCaptureCallee):
        if cs.callSpan.len < bestLen:
          bestLen = cs.callSpan.len
          sp = cs.callSpan
    if sp.len == 0'u32:
      let tid = u.spans.tokenAtLineCol(capLine, max(capCol, 0))
      if tid.isValid:
        sp = u.spans.token(tid).span

  some(MacroExpansionResult(
    found: true,
    callee: sess.conf.expandCaptureCallee,
    symKind: sess.conf.expandCaptureSymKind,
    levels: levels,
    beforeCode: sess.conf.expandCaptureBefore,
    expandedCode: sess.conf.expandCaptureAfter,
    steps: steps,
    file: canonFile,
    line: sess.conf.expandCaptureLine,
    col: sess.conf.expandCaptureCol,
    span: sp
  ))
