#
#
#           The Nim Compiler
#        (c) Copyright 2026 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Stateful interactive REPL session over the Nim VM with:
## - persistent multi-turn semantic and VM state,
## - top-level shadowing across turns (preserving old closures/procs),
## - atomic pre-execution rollback on compile, static-effect, and compile-time errors,
## - honest non-poisoning runtime error reporting (`CatchableError`, `VmMemLimitError`,
##   and host/interpreter `Defect` containment without fake runtime rollback),
## - explicit session `reset()`,
## - structured diagnostic & stdout capture,
## - binding introspection and budgeted value formatting.

import
  ast, astalgo, idents, lexer, lineinfos, llstream, modulegraphs, msgs,
  nimeval, options, parser, pathutils, pipelines, renderer, scriptconfig, sem,
  semdata, sempass2, types, vm, vmdef, vmlayout, vmmem

import std/[algorithm, importutils, intsets, os, sets, strtabs, strutils, tables]

when defined(nimPreviewSlimSystem):
  import std/[assertions, formatfloat]

export
  vmdef.TSandboxFlags, vmdef.TSandboxFlag,
  options.SourceProvider,
  lineinfos.Severity,
  vmdef.VmArgs,
  vm.getString, vm.getInt, vm.getFloat, vm.getBool, vm.getNode,
  vm.setResult,
  vmmem.VmMemLimitError, vmmem.VmStepLimitError

type
  TurnStatus* = enum
    tsOk, tsCompileError, tsPolicyBlocked, tsRuntimeError,
    tsMemoryLimit, tsStepLimit, tsInternalError

  ReplDiagnostic* = object
    severity*: Severity
    file*: string
    line*, col*: int
    msg*: string

  TurnEffects* = object
    tags*: seq[string]
    raises*: seq[string]
    canRaiseDefect*: bool

  ReplSymbolInfo* = object
    found*: bool
    name*: string
    kind*: string
    typeRepr*: string
    valueRepr*: string
    effectsRepr*: string

  TurnResult* = object
    status*: TurnStatus
    hasValue*: bool
    valueNode*: PNode
    valueType*: PType
    valueTypeStr*: string
    stdoutBuf*: string
    diagnostics*: seq[ReplDiagnostic]
    effects*: TurnEffects
    vmHeapBytes*: int
    stepsExecuted*: int64

  EffectPolicy* = proc (effects: TurnEffects; checkedAst: PNode): bool {.closure, gcsafe.}

  CaptureState = ref object
    diags: seq[ReplDiagnostic]
    stdoutLines: seq[string]
    capturingDiags: bool
    capturingStdout: bool

  RegisteredRoutine = object
    pkg, module, name: string
    impl: proc (a: VmArgs) {.closure, gcsafe.}

  ReplSession* = ref object
    interp*: Interpreter
    semantic*: PContext
    turnIndex*: int
    effectPolicy*: EffectPolicy
    scriptName: string
    searchPaths: seq[string]
    flags: TSandboxFlags
    defines: seq[(string, string)]
    registerOps: bool
    sourceProvider: SourceProvider
    maxHeapBytes: int
    maxStepsVal: int64
    pureOpsRegistered: bool
    routines: seq[RegisteredRoutine]
    preloadedFileIdxs: IntSet
    preloadedModuleNames: seq[string]
    destroyed: bool
    capture: CaptureState

  IfaceSnapshot = object
    valid: bool
    convertersLen: int
    patternsLen: int
    pureEnumsLen: int
    interf: TStrTable
    interfHidden: TStrTable

  SemCheckpoint = object
    moduleScopeSymbols: TStrTable
    topLevelScope: PScope
    topLevelScopeSymbols: TStrTable
    imports: seq[ImportedModule]
    convertersLen: int
    patternsLen: int
    pureEnumFields: TStrTable
    userPragmas: TStrTable
    optionStack: seq[POptionEntry]
    options: TOptions
    notes: TNoteKinds
    warningAsErrors: TNoteKinds
    features: set[Feature]
    genericsLen: int
    lastGenericIdx: int
    unusedImportsLen: int
    importModuleMap: Table[int, int]
    importModuleLookup: Table[int, seq[int]]
    includedFiles: IntSet
    unknownIdents: IntSet
    topStmts: int
    iface: IfaceSnapshot
    errorCounter: int
    exitcode: int8

const
  NonExprTailKinds = {
    nkEmpty, nkCommentStmt,
    nkVarSection, nkLetSection, nkConstSection, nkTypeSection,
    nkProcDef, nkFuncDef, nkMethodDef, nkIteratorDef,
    nkTemplateDef, nkMacroDef, nkConverterDef,
    nkImportStmt, nkImportExceptStmt, nkFromStmt,
    nkExportStmt, nkExportExceptStmt, nkIncludeStmt,
    nkAsgn, nkDiscardStmt,
    nkForStmt, nkWhileStmt, nkRaiseStmt, nkPragma,
    nkReturnStmt, nkBreakStmt, nkContinueStmt,
    nkUsingStmt, nkMixinStmt, nkBindStmt, nkDefer
  }

  StackTraceBanner = "stack trace: (most recent call last)"

proc requireSession(s: ReplSession) =
  if s == nil or s.destroyed or s.interp == nil:
    raise newException(ValueError, "REPL session has been destroyed or is nil")

proc cloneStrTable(t: TStrTable): TStrTable =
  if t.counter == 0:
    return initStrTable()
  result = initStrTable(t.counter)
  for sym in t.data:
    if sym != nil:
      strTableAdd(result, sym)

proc cloneIntSet(src: IntSet): IntSet =
  result = initIntSet()
  for v in src:
    result.incl(v)

proc cloneImports(src: seq[ImportedModule]): seq[ImportedModule] =
  result = newSeqOfCap[ImportedModule](src.len)
  for im in src:
    case im.mode
    of importAll:
      result.add ImportedModule(m: im.m, mode: importAll)
    of importSet:
      result.add ImportedModule(
        m: im.m,
        mode: importSet,
        imported: cloneIntSet(im.imported),
        importedNames: cloneIntSet(im.importedNames)
      )
    of importExcept:
      result.add ImportedModule(
        m: im.m,
        mode: importExcept,
        exceptSet: cloneIntSet(im.exceptSet)
      )

proc cloneOptionStack(src: seq[POptionEntry]): seq[POptionEntry] =
  result = newSeqOfCap[POptionEntry](src.len)
  for entry in src:
    if entry == nil:
      result.add nil
    else:
      var copyEntry = POptionEntry()
      copyEntry[] = entry[]
      result.add copyEntry

proc cloneImportLookup(src: Table[int, seq[int]]): Table[int, seq[int]] =
  result = initTable[int, seq[int]]()
  for k, v in src.pairs:
    result[k] = v

proc takeCheckpoint(c: PContext): SemCheckpoint =
  privateAccess(Iface)
  let conf = c.config
  result = SemCheckpoint(
    moduleScopeSymbols: cloneStrTable(c.moduleScope.symbols),
    topLevelScope: c.topLevelScope,
    topLevelScopeSymbols: cloneStrTable(c.topLevelScope.symbols),
    imports: cloneImports(c.imports),
    convertersLen: c.converters.len,
    patternsLen: c.patterns.len,
    pureEnumFields: cloneStrTable(c.pureEnumFields),
    userPragmas: cloneStrTable(c.userPragmas),
    optionStack: cloneOptionStack(c.optionStack),
    options: conf.options,
    notes: conf.notes,
    warningAsErrors: conf.warningAsErrors,
    features: c.features,
    genericsLen: c.generics.len,
    lastGenericIdx: c.lastGenericIdx,
    unusedImportsLen: c.unusedImports.len,
    importModuleMap: c.importModuleMap,
    importModuleLookup: cloneImportLookup(c.importModuleLookup),
    includedFiles: cloneIntSet(c.includedFiles),
    unknownIdents: cloneIntSet(c.unknownIdents),
    topStmts: c.topStmts,
    errorCounter: conf.errorCounter,
    exitcode: conf.exitcode
  )
  let pos = c.module.position
  if pos >= 0 and pos < c.graph.ifaces.len:
    let iface = c.graph.ifaces[pos]
    result.iface = IfaceSnapshot(
      valid: true,
      convertersLen: iface.converters.len,
      patternsLen: iface.patterns.len,
      pureEnumsLen: iface.pureEnums.len,
      interf: cloneStrTable(iface.interf),
      interfHidden: cloneStrTable(iface.interfHidden)
    )

proc restoreCheckpoint(c: PContext; vmCtx: PCtx; cp: SemCheckpoint) =
  privateAccess(Iface)
  let conf = c.config
  c.moduleScope.symbols = cp.moduleScopeSymbols
  c.topLevelScope = cp.topLevelScope
  c.topLevelScope.symbols = cp.topLevelScopeSymbols
  c.currentScope = c.topLevelScope
  while c.graph.owners.len > 0 and getCurrOwner(c).kind != skModule:
    popOwner(c)
  while c.p != nil and c.p.owner.kind != skModule:
    c.p = c.p.next
  c.imports = cp.imports
  c.converters.setLen(cp.convertersLen)
  c.patterns.setLen(cp.patternsLen)
  c.pureEnumFields = cp.pureEnumFields
  c.userPragmas = cp.userPragmas
  c.optionStack = cp.optionStack
  conf.options = cp.options
  conf.notes = cp.notes
  conf.warningAsErrors = cp.warningAsErrors
  c.features = cp.features
  c.generics.setLen(cp.genericsLen)
  c.lastGenericIdx = cp.lastGenericIdx
  c.unusedImports.setLen(cp.unusedImportsLen)
  c.importModuleMap = cp.importModuleMap
  c.importModuleLookup = cp.importModuleLookup
  c.includedFiles = cp.includedFiles
  c.unknownIdents = cp.unknownIdents
  c.topStmts = cp.topStmts
  c.bodyTasks.setLen(0)
  c.bodyTaskIndex.clear()
  if cp.iface.valid:
    let pos = c.module.position
    if pos >= 0 and pos < c.graph.ifaces.len:
      c.graph.ifaces[pos].converters.setLen(cp.iface.convertersLen)
      c.graph.ifaces[pos].patterns.setLen(cp.iface.patternsLen)
      c.graph.ifaces[pos].pureEnums.setLen(cp.iface.pureEnumsLen)
      c.graph.ifaces[pos].interf = cp.iface.interf
      c.graph.ifaces[pos].interfHidden = cp.iface.interfHidden
  conf.errorCounter = cp.errorCounter
  conf.exitcode = cp.exitcode
  if vmCtx != nil:
    vmCtx.oldErrorCount = conf.errorCounter

proc rollbackTurnBindings(c: PContext; cp: SemCheckpoint) =
  ## Roll back newly-introduced turn-local symbol bindings after an unhandled
  ## runtime exception (`tsRuntimeError`) so zero-initialized bindings never
  ## leak into subsequent turns, while preserving mutations to prior globals.
  privateAccess(Iface)
  c.moduleScope.symbols = cp.moduleScopeSymbols
  c.topLevelScope.symbols = cp.topLevelScopeSymbols
  c.currentScope = c.topLevelScope
  if cp.iface.valid:
    let pos = c.module.position
    if pos >= 0 and pos < c.graph.ifaces.len:
      c.graph.ifaces[pos].interf = cp.iface.interf
      c.graph.ifaces[pos].interfHidden = cp.iface.interfHidden

proc symShadowedBy(oldSym, newSym: PSym): bool =
  if oldSym.name.id != newSym.name.id:
    return false
  # Module names coexist with overloadable symbols in Nim scopes only when both
  # are overloadable; redefining a non-overloadable symbol or shadowing across
  # non-overloadable/overloadable kinds replaces the prior binding.
  if newSym.kind notin OverloadableSyms or oldSym.kind notin OverloadableSyms:
    return true
  if oldSym.kind == skModule and newSym.kind == skModule:
    return true
  if oldSym.kind == newSym.kind:
    if oldSym.typ != nil and newSym.typ != nil and
        oldSym.typ.n != nil and newSym.typ.n != nil:
      let eq = equalParams(oldSym.typ.n, newSym.typ.n)
      if eq in {paramsEqual, paramsIncompatible}:
        return true
    elif oldSym.kind in {skTemplate, skMacro}:
      # Untyped templates/macros may have nil typ or identical AST param counts.
      if oldSym.ast != nil and newSym.ast != nil and
          oldSym.ast.len > paramsPos and newSym.ast.len > paramsPos and
          oldSym.ast[paramsPos].len == newSym.ast[paramsPos].len:
        return true
  result = false

proc commitTurnScope(c: PContext; turnScope: PScope) =
  ## Commits symbols declared in `turnScope` into `c.topLevelScope`, shadowing
  ## conflicting prior-turn symbols while keeping old `PSym` objects intact for
  ## already-compiled closures/routines and preserving non-conflicting overloads.
  var newSyms: seq[PSym] = @[]
  for sym in turnScope.symbols:
    newSyms.add sym

  if newSyms.len > 0:
    var merged = initStrTable()
    for oldSym in c.topLevelScope.symbols:
      var shadowed = false
      for newSym in newSyms:
        if symShadowedBy(oldSym, newSym):
          shadowed = true
          break
      if not shadowed:
        strTableAdd(merged, oldSym)
    for newSym in newSyms:
      strTableAdd(merged, newSym)
    c.topLevelScope.symbols = merged

  c.currentScope = c.topLevelScope

proc isCandidateTailExpr(n: PNode): bool =
  if n == nil:
    return false
  if n.kind in NonExprTailKinds:
    return false
  case n.kind
  of nkIfStmt, nkWhenStmt:
    # Only value-candidate if it has an `else` branch; an `if` without `else`
    # is always a statement.
    result = n.len > 0 and n[^1].kind == nkElse
  else:
    result = true

proc splitPrefixAndTail(parsed: PNode): tuple[prefix, tail: PNode] =
  result = (nil, nil)
  if parsed == nil or parsed.kind == nkEmpty:
    return (nil, nil)
  if parsed.kind != nkStmtList:
    if isCandidateTailExpr(parsed):
      return (nil, parsed)
    else:
      return (parsed, nil)

  var lastIdx = -1
  for i in countdown(parsed.len - 1, 0):
    if parsed[i].kind notin {nkEmpty, nkCommentStmt}:
      lastIdx = i
      break

  if lastIdx < 0:
    return (nil, nil)

  let lastStmt = parsed[lastIdx]
  if isCandidateTailExpr(lastStmt):
    if lastIdx > 0:
      var pref = newNodeI(nkStmtList, parsed.info)
      for i in 0 ..< lastIdx:
        if parsed[i].kind notin {nkEmpty, nkCommentStmt}:
          pref.add parsed[i]
      if pref.len > 0:
        result.prefix = pref
    result.tail = lastStmt
  else:
    result.prefix = parsed
    result.tail = nil

proc collectEffects(effectsNode: PNode; canRaiseDefect: bool; dst: var TurnEffects) =
  if canRaiseDefect:
    dst.canRaiseDefect = true
  if effectsNode == nil or effectsNode.kind != nkEffectList or
      effectsNode.len < effectListLen:
    return
  let tagsNode = effectsNode[tagEffects]
  if tagsNode != nil:
    for e in items(tagsNode):
      if e.typ != nil:
        let name = typeToString(e.typ.skipTypes(skipPtrs))
        if name.len > 0 and name notin dst.tags:
          dst.tags.add name
  let excNode = effectsNode[exceptionEffects]
  if excNode != nil:
    for e in items(excNode):
      if e.typ != nil:
        let name = typeToString(e.typ.skipTypes(skipPtrs))
        if name.len > 0 and name notin dst.raises:
          dst.raises.add name

proc combineCheckedAst(checkedPrefix, checkedTail: PNode): PNode =
  if checkedPrefix != nil and checkedTail != nil:
    result = newNodeI(nkStmtList, checkedPrefix.info)
    if checkedPrefix.kind == nkStmtList:
      for child in checkedPrefix:
        result.add child
    else:
      result.add checkedPrefix
    result.add checkedTail
  elif checkedPrefix != nil:
    result = checkedPrefix
  else:
    result = checkedTail

proc queryTurnEffects(c: PContext; module: PSym;
                      checkedPrefix, checkedTail: PNode): TurnEffects =
  ## Runs `trackStmtEffects` on checked prefix and tail ASTs without emitting
  result = TurnEffects()
  ## duplicate diagnostics (semcheck already emitted real diagnostics).
  let conf = c.config
  let savedHook = conf.structuredErrorHook
  let savedOutputs = conf.m.errorOutputs
  let savedWarn = conf.warnCounter
  let savedHint = conf.hintCounter
  let savedErr = conf.errorCounter
  conf.structuredErrorHook = nil
  conf.m.errorOutputs = {}
  defer:
    conf.structuredErrorHook = savedHook
    conf.m.errorOutputs = savedOutputs
    conf.warnCounter = savedWarn
    conf.hintCounter = savedHint
    conf.errorCounter = savedErr

  if checkedPrefix != nil and checkedPrefix.kind != nkEmpty:
    let (eff, defect) = trackStmtEffects(c, module, checkedPrefix, isTopLevel = true)
    collectEffects(eff, defect, result)
  if checkedTail != nil and checkedTail.kind != nkEmpty:
    let (eff, defect) = trackStmtEffects(c, module, checkedTail, isTopLevel = true)
    collectEffects(eff, defect, result)

proc initReplState(s: ReplSession) =
  let interp = createInterpreter(
    scriptName = s.scriptName,
    searchPaths = s.searchPaths,
    flags = s.flags,
    defines = s.defines,
    registerOps = s.registerOps,
    sourceProvider = s.sourceProvider
  )
  let graph = interp.getGraph()
  let conf = graph.config
  let mainMod = interp.getMainModule()
  let idgen = interp.getIdgen()

  # Enable ERecoverableError recovery inside semWithPContextImpl (sem.nim:1009)
  # instead of exiting the host process on compile/runtime errors.
  conf.setErrorMaxHighMaybe()
  conf.m.errorOutputs = {}

  let cap = CaptureState(
    diags: @[],
    stdoutLines: @[],
    capturingDiags: false,
    capturingStdout: false
  )

  conf.structuredErrorHook = proc (config: ConfigRef; info: TLineInfo; msg: string;
                                   severity: Severity) {.gcsafe.} =
    if severity == Severity.Error and cap.capturingStdout:
      # Prevent the formatted compiler error line from entering stdoutBuf.
      cap.capturingStdout = false
    if cap.capturingDiags:
      let file =
        if info != unknownLineInfo: toFilename(config, info)
        else: ""
      let line = if info != unknownLineInfo: toLinenumber(info) else: 0
      let col = if info != unknownLineInfo: toColumn(info) + ColOffset else: 0
      cap.diags.add ReplDiagnostic(
        severity: severity,
        file: file,
        line: line,
        col: col,
        msg: msg
      )

  let semantic = preparePContext(graph, mainMod, idgen)

  # Warm up system import once before adjusting scope depths, so even if Turn 1
  # fails and rolls back, `system` stays cleanly imported in `moduleScope` and
  # `c.imports`.
  let warmupName =
    if s.scriptName.len > 0: s.scriptName
    else: "repl_init.nim"
  let warmupAst = parseString("discard", graph.cache, conf, warmupName)
  discard semWithPContext(semantic, warmupAst)

  # Position committed scopes at depths 0 (moduleScope) and 1 (topLevelScope)
  # so every tentative turn scope opened as a child of `topLevelScope` sits at
  # depth 2:
  # - `isTopLevel(c)` (`depthLevel <= 2`) remains true for `sfGlobal`, `import`,
  #   `from`, `export`, `converter`, `method`, `using`, and generic instantiation.
  # - `isShadowScope(turnScope)` (`parent.depthLevel == depthLevel`) is false, so
  #   redefining a proc in a new turn does not collide with prior turns in
  #   `searchForProc`, while duplicate definitions inside the same turn still error.
  # - `lastOverloadScope` gives turnScope depth 2 > committed depth 1 > imports 0,
  #   so a redefined proc shadows prior-turn overloads of identical signature even
  #   within the same turn before commit.
  semantic.moduleScope.depthLevel = 0
  semantic.topLevelScope.depthLevel = 1
  semantic.currentScope = semantic.topLevelScope

  s.interp = interp
  s.semantic = semantic
  s.capture = cap
  s.turnIndex = 0

  let ctx = PCtx(graph.vm)
  if ctx != nil:
    if s.pureOpsRegistered:
      registerPureVmOps(ctx)
    if s.maxHeapBytes > 0:
      ctx.mem.maxBytesInUse = s.maxHeapBytes
    if s.maxStepsVal > 0:
      ctx.maxSteps = s.maxStepsVal
  s.preloadedFileIdxs = initIntSet()
  for i in 0 ..< graph.ifaces.len:
    if i != mainMod.fileIdx.int and graph.ifaces[i].module != nil:
      s.preloadedFileIdxs.incl(i)
  for r in s.routines:
    nimeval.implementRoutine(interp, r.pkg, r.module, r.name, r.impl)

proc createReplSession*(scriptName: string;
                        searchPaths: openArray[string];
                        flags: TSandboxFlags = {};
                        defines = @[("nimscript", "true")];
                        registerOps = true;
                        sourceProvider: SourceProvider = nil;
                        effectPolicy: EffectPolicy = nil;
                        maxSteps: int64 = 0): ReplSession =
  result = ReplSession(
    effectPolicy: effectPolicy,
    scriptName: scriptName,
    searchPaths: @searchPaths,
    flags: flags,
    defines: @defines,
    registerOps: registerOps,
    sourceProvider: sourceProvider,
    maxHeapBytes: 0,
    maxStepsVal: maxSteps,
    pureOpsRegistered: false,
    routines: @[],
    destroyed: false
  )
  initReplState(result)

proc fullReset*(s: ReplSession) =
  ## Destroys the underlying `Interpreter` and `ModuleGraph` completely and
  ## rebuilds a fresh session from scratch (dropping all preloaded modules).
  requireSession(s)
  let oldInterp = s.interp
  s.semantic = nil
  s.capture = nil
  s.interp = nil
  s.preloadedFileIdxs = initIntSet()
  s.preloadedModuleNames.setLen(0)
  if oldInterp != nil:
    destroyInterpreter(oldInterp)
  initReplState(s)

proc reset*(s: ReplSession) =
  ## Discards all live REPL bindings, non-preloaded user/VFS modules, and VM
  ## memory/globals while reusing already-compiled `system` and `preloadModules`
  ## modules in `ModuleGraph` for fast sub-millisecond resets.
  requireSession(s)
  let graph = s.interp.getGraph()
  let conf = graph.config
  let mainMod = s.interp.getMainModule()
  let idgen = s.interp.getIdgen()
  let mainIdx = mainMod.fileIdx
  let sysIdx = conf.m.systemFileIdx

  # 1. Evict all non-preloaded, non-system, non-main modules from ModuleGraph.
  var toEvict: seq[FileIndex] = @[]
  for i in 0'i32 ..< graph.ifaces.len.int32:
    if i == mainIdx.int32 or i == sysIdx.int32: continue
    if i.int in s.preloadedFileIdxs: continue
    if graph.ifaces[i].module != nil:
      toEvict.add FileIndex(i)
  for ev in toEvict:
    discard modulegraphs.invalidateModule(graph, ev, keepMainModule = true)

  # 2. Reset mainMod's interfaces, deps, and macrocache tables.
  modulegraphs.resetMainModule(graph, mainIdx)

  # 3. Dispose old VM memory/context completely and allocate a fresh PCtx.
  let oldVm = PCtx(graph.vm)
  graph.vm = nil
  if oldVm != nil:
    disposeMemory(oldVm.mem)
    reset(oldVm[])

  var newVm = newCtx(mainMod, graph.cache, graph, idgen)
  newVm.mode = emRepl
  newVm.features = s.flags
  if s.registerOps:
    newVm.registerAdditionalOps()
    if isDefined(conf, "nimscript"):
      newVm.registerNimScriptOps(s.scriptName)
  if s.pureOpsRegistered:
    registerPureVmOps(newVm)
  if s.maxHeapBytes > 0:
    newVm.mem.maxBytesInUse = s.maxHeapBytes
  if s.maxStepsVal > 0:
    newVm.maxSteps = s.maxStepsVal
  graph.vm = newVm

  for r in s.routines:
    nimeval.implementRoutine(s.interp, r.pkg, r.module, r.name, r.impl)

  # 4. Reset diagnostics/error state and create a clean PContext for mainMod.
  conf.errorCounter = 0
  conf.warnCounter = 0
  conf.hintCounter = 0
  conf.exitcode = 0'i8
  s.capture.diags.setLen(0)
  s.capture.stdoutLines.setLen(0)
  s.capture.capturingDiags = false
  s.capture.capturingStdout = false

  let semantic = preparePContext(graph, mainMod, idgen)
  let warmupName =
    if s.scriptName.len > 0: s.scriptName
    else: "repl_init.nim"
  let warmupAst = parseString("discard", graph.cache, conf, warmupName)
  discard semWithPContext(semantic, warmupAst)

  semantic.moduleScope.depthLevel = 0
  semantic.topLevelScope.depthLevel = 1
  semantic.currentScope = semantic.topLevelScope
  s.semantic = semantic
  s.turnIndex = 0
  newVm.oldErrorCount = conf.errorCounter

proc preloadModules*(s: ReplSession; modules: openArray[string]): seq[string] =
  ## Pre-compiles `modules` (and their transitive dependencies) into the
  ## session's `ModuleGraph` without importing any symbols into the user's REPL
  ## namespace (`listSymbols` and `listBindings` remain untouched).
  ## Returns the subset of `modules` that resolved and compiled cleanly.
  requireSession(s)
  result = @[]
  if modules.len == 0:
    return
  let graph = s.interp.getGraph()
  let conf = graph.config
  let mainMod = s.interp.getMainModule()
  let idgen = s.interp.getIdgen()
  let vmCtx = PCtx(graph.vm)
  let mainIdx = mainMod.fileIdx
  let mainPath = toFullPath(conf, mainIdx)

  let savedHook = conf.structuredErrorHook
  let savedOutputs = conf.m.errorOutputs
  let savedNotes = conf.notes
  let savedErr = conf.errorCounter
  let savedWarn = conf.warnCounter
  let savedHint = conf.hintCounter
  let savedExit = conf.exitcode
  let savedImportDeps =
    if graph.importDeps.hasKey(mainIdx): graph.importDeps[mainIdx]
    else: @[]
  let hadImportDeps = graph.importDeps.hasKey(mainIdx)
  let savedMaxSteps = if vmCtx != nil: vmCtx.maxSteps else: 0'i64
  let savedMaxHeap = if vmCtx != nil: vmCtx.mem.maxBytesInUse else: 0

  conf.structuredErrorHook = nil
  conf.m.errorOutputs = {}
  if vmCtx != nil:
    vmCtx.maxSteps = 0
    vmCtx.stepCount = 0
    vmCtx.mem.maxBytesInUse = 0

  defer:
    conf.structuredErrorHook = savedHook
    conf.m.errorOutputs = savedOutputs
    conf.notes = savedNotes
    conf.errorCounter = savedErr
    conf.warnCounter = savedWarn
    conf.hintCounter = savedHint
    conf.exitcode = savedExit
    if hadImportDeps:
      graph.importDeps[mainIdx] = savedImportDeps
    else:
      graph.importDeps.del(mainIdx)
    graph.clearDepsFrom(mainIdx, keepTarget = conf.m.systemFileIdx)
    setupGlobalCtx(mainMod, graph, idgen)
    if vmCtx != nil:
      vmCtx.maxSteps = savedMaxSteps
      vmCtx.stepCount = 0
      vmCtx.mem.maxBytesInUse = savedMaxHeap
      vmCtx.oldErrorCount = conf.errorCounter
      vmCtx.currentExceptionA = 0
      vmCtx.currentExceptionB = 0
      vmCtx.exceptionInstr = 0

  for modSpec in modules:
    let trimmed = modSpec.strip()
    if trimmed.len == 0:
      continue
    let modPath = findModule(conf, trimmed, mainPath)
    if modPath.isEmpty:
      continue
    let fIdx = fileInfoIdx(conf, modPath)
    if fIdx == InvalidFileIdx or fIdx == mainIdx:
      continue

    let errBefore = conf.errorCounter
    var ok = true
    if graph.getModule(fIdx) == nil:
      try:
        discard graph.importModuleCallback(graph, mainMod, fIdx)
      except ERecoverableError, CatchableError:
        ok = false
    if ok and conf.errorCounter == errBefore and graph.getModule(fIdx) != nil:
      result.add trimmed
      if trimmed notin s.preloadedModuleNames:
        s.preloadedModuleNames.add trimmed
    else:
      conf.errorCounter = errBefore
      conf.exitcode = savedExit
      if vmCtx != nil:
        vmCtx.oldErrorCount = errBefore

  for i in 0 ..< graph.ifaces.len:
    if i != mainIdx.int and graph.ifaces[i].module != nil:
      s.preloadedFileIdxs.incl(i)

proc warmModules*(s: ReplSession; modules: openArray[string]): seq[string] {.inline.} =
  ## Convenience alias for `preloadModules`.
  preloadModules(s, modules)

proc preloadedModules*(s: ReplSession): seq[string] =
  ## Returns the module specs successfully pre-warmed into this session.
  requireSession(s)
  result = s.preloadedModuleNames

proc setSourceProvider*(s: ReplSession; provider: SourceProvider) =
  ## Replaces the active `SourceProvider` on a live or pre-warmed session
  ## (for example, attaching host VFS/filesystem bridges after Wizer pre-init).
  requireSession(s)
  if provider != nil:
    if provider.exists == nil or provider.read == nil or provider.canonicalize == nil:
      raise newException(ValueError, "source provider requires exists, read and canonicalize")
  s.sourceProvider = provider
  let conf = s.interp.getGraph().config
  conf.sourceProvider = provider
  if conf.packageNameCache != nil:
    conf.packageNameCache.clear()

proc addSearchPath*(s: ReplSession; path: string) =
  ## Appends `path` to the session's module search paths if not already present.
  requireSession(s)
  if path.len == 0:
    return
  if path notin s.searchPaths:
    s.searchPaths.add path
  let conf = s.interp.getGraph().config
  let absDir = AbsoluteDir(path)
  if absDir notin conf.searchPaths:
    conf.searchPaths.add absDir

proc clearRoutines*(s: ReplSession) =
  ## Clears stored host-routine registrations on `s` (for example when reusing
  ## a pre-warmed session for a new host bridge).
  requireSession(s)
  s.routines.setLen(0)

proc implementRoutine*(s: ReplSession; pkg, module, name: string;
                       impl: proc (a: VmArgs) {.closure, gcsafe.}) =
  requireSession(s)
  var updated = false
  for i in 0 ..< s.routines.len:
    if s.routines[i].pkg == pkg and s.routines[i].module == module and
        s.routines[i].name == name:
      s.routines[i].impl = impl
      updated = true
      break
  if not updated:
    s.routines.add RegisteredRoutine(pkg: pkg, module: module, name: name, impl: impl)
  nimeval.implementRoutine(s.interp, pkg, module, name, impl)

proc setEffectPolicy*(s: ReplSession; policy: EffectPolicy) =
  requireSession(s)
  s.effectPolicy = policy

proc identCache*(s: ReplSession): IdentCache =
  ## Returns the session's shared `IdentCache` for constructing AST nodes
  ## inside host-implemented VM callbacks.
  if s != nil and s.semantic != nil:
    result = s.semantic.cache
  else:
    result = nil

proc vmCtx*(s: ReplSession): PCtx =
  ## Returns the underlying VM execution context for host bridges (`vmmem`,
  ## foreign-region registration, and custom pure-op profiles).
  requireSession(s)
  result = PCtx(s.interp.getGraph().vm)

proc setMaxHeapBytes*(s: ReplSession; maxBytes: int) =
  ## Sets the VM heap allocation ceiling (`0` disables the limit).
  requireSession(s)
  s.maxHeapBytes = maxBytes
  let ctx = PCtx(s.interp.getGraph().vm)
  if ctx != nil:
    ctx.mem.maxBytesInUse = maxBytes

proc setMaxSteps*(s: ReplSession; maxSteps: int64) =
  ## Sets the per-turn VM instruction step budget (`<= 0` disables the limit).
  requireSession(s)
  s.maxStepsVal = maxSteps
  let ctx = PCtx(s.interp.getGraph().vm)
  if ctx != nil:
    ctx.maxSteps = maxSteps

proc maxSteps*(s: ReplSession): int64 =
  ## Returns the configured per-turn VM instruction step budget.
  requireSession(s)
  s.maxStepsVal

proc registerPureOps*(s: ReplSession) =
  ## Registers only host-FS-free, process-free VM ops (for browser WASM hosts
  ## initialized with `registerOps = false`).
  requireSession(s)
  s.pureOpsRegistered = true
  let ctx = PCtx(s.interp.getGraph().vm)
  if ctx != nil:
    registerPureVmOps(ctx)

proc resolveLoadedModuleIdx(s: ReplSession; nameOrPath: string): FileIndex =
  result = InvalidFileIdx
  if nameOrPath.len == 0:
    return
  let graph = s.interp.getGraph()
  let conf = graph.config
  let mainMod = s.interp.getMainModule()
  let mainIdx = mainMod.fileIdx
  let sysIdx = conf.m.systemFileIdx

  proc isEvictable(idx: FileIndex): bool =
    if idx == InvalidFileIdx or idx == mainIdx or idx == sysIdx:
      return false
    let m = graph.getModule(idx)
    if m != nil:
      if sfMainModule in m.flags or sfSystemModule in m.flags:
        return false
      return true
    result = graph.inclToMod.hasKey(idx)

  # 1. Try compiler module/file resolution relative to main REPL module.
  let mainPath = toFullPath(conf, mainIdx)
  let modPath = findModule(conf, nameOrPath, mainPath)
  if not modPath.isEmpty and fileInfoKnown(conf, modPath):
    let idx = fileInfoIdx(conf, modPath)
    if isEvictable(idx):
      return idx

  let directFile = findFile(conf, nameOrPath)
  if not directFile.isEmpty and fileInfoKnown(conf, directFile):
    let idx = fileInfoIdx(conf, directFile)
    if isEvictable(idx):
      return idx

  for candidate in [nameOrPath, addFileExt(nameOrPath, NimExt)]:
    let absCand = AbsoluteFile(candidate)
    if not absCand.isEmpty and fileInfoKnown(conf, absCand):
      let idx = fileInfoIdx(conf, absCand)
      if isEvictable(idx):
        return idx

  # 2. Match against already-loaded modules by normalized path, module name,
  #    import alias, or filename stem.
  let normTarget = normalizedPath(nameOrPath)
  let targetStem = splitFile(nameOrPath).name
  var nameMatch = InvalidFileIdx
  var styleMatch = InvalidFileIdx
  var stemMatch = InvalidFileIdx

  for i in 0'i32 ..< graph.ifaces.len.int32:
    let m = graph.ifaces[i].module
    if m == nil: continue
    let idx = FileIndex(i)
    if not isEvictable(idx): continue
    let full = normalizedPath(toFullPath(conf, idx))
    if full == normTarget:
      return idx
    if m.name.s == nameOrPath:
      nameMatch = idx
    elif styleMatch == InvalidFileIdx and cmpIgnoreStyle(m.name.s, nameOrPath) == 0:
      styleMatch = idx
    elif stemMatch == InvalidFileIdx and targetStem.len > 0 and
        cmpIgnoreStyle(splitFile(full).name, targetStem) == 0:
      stemMatch = idx

  if nameMatch != InvalidFileIdx: return nameMatch
  if styleMatch != InvalidFileIdx: return styleMatch
  if stemMatch != InvalidFileIdx: return stemMatch

  # 3. Check REPL import aliases (e.g. `import myhelpers as mh`).
  if s.semantic != nil:
    for im in s.semantic.imports:
      if im.m != nil:
        let idx = im.m.position.FileIndex
        if isEvictable(idx) and
            (im.m.name.s == nameOrPath or cmpIgnoreStyle(im.m.name.s, nameOrPath) == 0):
          return idx

  # 4. Check tracked include files.
  for incIdx in graph.inclToMod.keys:
    if not isEvictable(incIdx): continue
    let full = normalizedPath(toFullPath(conf, incIdx))
    if full == normTarget or
        (targetStem.len > 0 and cmpIgnoreStyle(splitFile(full).name, targetStem) == 0):
      return incIdx

proc filterScopeModules(scope: PScope; evictedSet: IntSet) =
  if scope == nil: return
  var kept = initStrTable()
  for sym in scope.symbols:
    if sym.kind == skModule and sym.position in evictedSet:
      continue
    strTableAdd(kept, sym)
  scope.symbols = kept

proc purgeVmModuleCaches(vmCtx: PCtx; evicted: openArray[FileIndex]) =
  if vmCtx == nil or evicted.len == 0:
    return
  privateAccess(LayoutCache)
  privateAccess(VmMemory)

  template delItemIdKeys(tab; targetMod: int32) =
    var toDel: seq[ItemId] = @[]
    for k in tab.keys:
      if k.module == targetMod:
        toDel.add k
    for k in toDel:
      tab.del k

  for ev in evicted:
    let evIdx = ev.int32
    let loId = toId(itemId(evIdx, 0'i32))
    let hiId = toId(itemId(evIdx + 1'i32, 0'i32))
    let loBk = toId(backendItemId(evIdx, 0'i32))
    let hiBk = toId(backendItemId(evIdx + 1'i32, 0'i32))

    var staleProcs: seq[int] = @[]
    for k in vmCtx.procToCodePos.keys:
      if (k >= loId and k < hiId) or (k >= loBk and k < hiBk):
        staleProcs.add k
    for k in staleProcs:
      vmCtx.procToCodePos.del k

    var staleExc: seq[int] = @[]
    for k in vmCtx.excNames.keys:
      if (k >= loId and k < hiId) or (k >= loBk and k < hiBk):
        staleExc.add k
    for k in staleExc:
      vmCtx.excNames.del k

    delItemIdKeys(vmCtx.globalAddrs, evIdx)
    delItemIdKeys(vmCtx.constAddrs, evIdx)
    delItemIdKeys(vmCtx.procShapes, evIdx)
    delItemIdKeys(vmCtx.layouts.tab, evIdx)
    delItemIdKeys(vmCtx.mem.procIds, evIdx)

proc invalidateModule*(s: ReplSession; nameOrPath: string): bool =
  ## Evicts a previously loaded module (and any non-main transitive importers)
  ## from the session's `ModuleGraph`, REPL `PContext` import tables, and VM
  ## bytecode/address caches so a subsequent `import` re-reads updated source
  ## from `SourceProvider` without resetting unrelated REPL bindings.
  requireSession(s)
  let fileIdx = resolveLoadedModuleIdx(s, nameOrPath)
  if fileIdx == InvalidFileIdx:
    return false

  let graph = s.interp.getGraph()
  let evicted = modulegraphs.invalidateModule(graph, fileIdx, keepMainModule = true)
  if evicted.len == 0:
    return false

  var evictedSet = initIntSet()
  var evictedModIds = initIntSet()
  for ev in evicted:
    evictedSet.incl(ev.int)
    evictedModIds.incl(toId(itemId(ev.int32, 0'i32)))

  let c = s.semantic
  if c != nil:
    # Remove stale imports of evicted modules and collect their alias IDs.
    var keptImports: seq[ImportedModule] = @[]
    for im in c.imports:
      if im.m != nil and im.m.position in evictedSet:
        evictedModIds.incl(im.m.id)
        if c.importModuleMap.hasKey(im.m.id):
          evictedModIds.incl(c.importModuleMap[im.m.id])
      else:
        keptImports.add im
    c.imports = keptImports

    # Also collect any module alias symbols stored in REPL scopes.
    var scope = c.currentScope
    while scope != nil:
      for sym in scope.symbols:
        if sym.kind == skModule and sym.position in evictedSet:
          evictedModIds.incl(sym.id)
      scope = scope.parent

    # Strip evicted skModule bindings from REPL scopes while preserving all
    # user-defined bindings (`let`/`var`/`proc`/`type`/etc.) and other imports.
    filterScopeModules(c.moduleScope, evictedSet)
    filterScopeModules(c.topLevelScope, evictedSet)
    if c.currentScope != c.topLevelScope and c.currentScope != c.moduleScope:
      filterScopeModules(c.currentScope, evictedSet)

    var staleMapKeys: seq[int] = @[]
    for aliasId, realId in c.importModuleMap.pairs:
      if aliasId in evictedModIds or realId in evictedModIds:
        staleMapKeys.add aliasId
    for k in staleMapKeys:
      c.importModuleMap.del k

    var emptyLookupKeys: seq[int] = @[]
    for nameId, ids in c.importModuleLookup.mpairs:
      var keptIds: seq[int] = @[]
      for id in ids:
        if id notin evictedModIds:
          keptIds.add id
      if keptIds.len == 0:
        emptyLookupKeys.add nameId
      else:
        ids = keptIds
    for k in emptyLookupKeys:
      c.importModuleLookup.del k

    var keptUnused: seq[(PSym, TLineInfo)] = @[]
    for entry in c.unusedImports:
      if entry[0] == nil or entry[0].position notin evictedSet:
        keptUnused.add entry
    c.unusedImports = keptUnused

    var keptIndir = initHashSet[(int, int)]()
    for pair in c.exportIndirections:
      if pair[0] notin evictedModIds:
        var symEvicted = false
        for ev in evicted:
          let loId = toId(itemId(ev.int32, 0'i32))
          let hiId = toId(itemId(ev.int32 + 1'i32, 0'i32))
          if pair[1] >= loId and pair[1] < hiId:
            symEvicted = true
            break
        if not symEvicted:
          keptIndir.incl pair
    c.exportIndirections = keptIndir

    var keptConverters: seq[PSym] = @[]
    for conv in c.converters:
      if conv == nil or conv.itemId.module notin evictedSet:
        keptConverters.add conv
    c.converters = keptConverters

    var keptPatterns: seq[PSym] = @[]
    for pat in c.patterns:
      if pat == nil or pat.itemId.module notin evictedSet:
        keptPatterns.add pat
    c.patterns = keptPatterns

    var keptPureEnums = initStrTable()
    for sym in c.pureEnumFields:
      if sym.itemId.module notin evictedSet:
        strTableAdd(keptPureEnums, sym)
    c.pureEnumFields = keptPureEnums

    var keptGenerics: seq[TInstantiationPair] = @[]
    for gpair in c.generics:
      let gEv = gpair.genericSym != nil and gpair.genericSym.itemId.module in evictedSet
      let iEv = gpair.inst != nil and gpair.inst.sym != nil and
                gpair.inst.sym.itemId.module in evictedSet
      if not gEv and not iEv:
        keptGenerics.add gpair
    c.generics = keptGenerics

    for ev in evicted:
      c.includedFiles.excl(ev.int)

  let mainIdx = s.interp.getMainModule().fileIdx
  if graph.importDeps.hasKey(mainIdx):
    var keptMainDeps: seq[FileIndex] = @[]
    for dep in graph.importDeps[mainIdx]:
      if dep.int notin evictedSet:
        keptMainDeps.add dep
    graph.importDeps[mainIdx] = keptMainDeps

  purgeVmModuleCaches(PCtx(graph.vm), evicted)
  result = true

proc chunkFilename(s: ReplSession; chunkName: string; turnNum: int): string =
  if chunkName.len > 0:
    return chunkName
  let base = "repl_turn_" & $turnNum & ".nim"
  let dir = parentDir(s.scriptName)
  if dir.len > 0:
    result = dir / base
  else:
    result = base

proc evalChunk*(s: ReplSession; code: string; chunkName = ""): TurnResult =
  requireSession(s)
  let graph = s.interp.getGraph()
  let conf = graph.config
  let mainMod = s.interp.getMainModule()
  let idgen = s.interp.getIdgen()
  let vmCtx = PCtx(graph.vm)
  let c = s.semantic
  let cap = s.capture

  inc s.turnIndex
  let fname = chunkFilename(s, chunkName, s.turnIndex)

  cap.diags.setLen(0)
  cap.stdoutLines.setLen(0)
  cap.capturingDiags = true
  defer:
    cap.capturingDiags = false

  let cp = takeCheckpoint(c)

  proc ensureErrorDiag(fallbackMsg: string) =
    var hasErrDiag = false
    for d in cap.diags:
      if d.severity == Severity.Error:
        hasErrDiag = true
        break
    if not hasErrDiag and fallbackMsg.len > 0:
      cap.diags.add ReplDiagnostic(
        severity: Severity.Error,
        file: fname,
        line: 0,
        col: 0,
        msg: fallbackMsg
      )

  proc resetVmTransientState() =
    if vmCtx != nil:
      vmCtx.currentExceptionA = 0
      vmCtx.currentExceptionB = 0
      vmCtx.exceptionInstr = 0
      vmCtx.loopIterations = conf.maxLoopIterationsVM
      vmCtx.callDepth = conf.maxCallDepthVM
      vmCtx.maxSteps = s.maxStepsVal
      vmCtx.oldErrorCount = conf.errorCounter

  if vmCtx != nil:
    vmCtx.maxSteps = s.maxStepsVal
    vmCtx.stepCount = 0

  # 1. Parse source chunk (pre-execution: rollback semantic checkpoint on error).
  var parsed: PNode = nil
  var parseStatus = tsOk
  var parseErrMsg = ""
  try:
    parsed = parseString(code, graph.cache, conf, fname)
  except ERecoverableError:
    parseStatus = tsCompileError
  except VmMemLimitError as e:
    parseStatus = tsMemoryLimit
    parseErrMsg = e.msg
  except VmStepLimitError as e:
    parseStatus = tsStepLimit
    parseErrMsg = e.msg
  except CatchableError as e:
    parseStatus = tsCompileError
    parseErrMsg = e.msg
  except Defect as e:
    parseStatus = tsInternalError
    parseErrMsg = $e.name & ": " & e.msg

  if parseStatus != tsOk or conf.errorCounter > cp.errorCounter:
    let st = if parseStatus != tsOk: parseStatus else: tsCompileError
    ensureErrorDiag(parseErrMsg)
    restoreCheckpoint(c, vmCtx, cp)
    resetVmTransientState()
    return TurnResult(
      status: st,
      diagnostics: cap.diags,
      vmHeapBytes: vmCtx.mem.bytesInUse,
      stepsExecuted: vmCtx.stepCount
    )

  let (prefix, tailExpr) = splitPrefixAndTail(parsed)
  if prefix == nil and tailExpr == nil:
    return TurnResult(
      status: tsOk,
      diagnostics: cap.diags,
      vmHeapBytes: vmCtx.mem.bytesInUse,
      stepsExecuted: vmCtx.stepCount
    )

  # 2. Open tentative turn scope at depthLevel 2 (child of committed topLevelScope).
  let turnScope = PScope(
    parent: c.topLevelScope,
    symbols: initStrTable(),
    depthLevel: 2,
    optionStackLen: c.optionStack.len
  )
  c.currentScope = turnScope

  # 3. Semcheck prefix statements and optional trailing expression (pre-execution:
  #    syntax, type, semantic, and compile-time VM errors roll back cleanly
  #    without mutating live session bindings).
  var checkedPrefix: PNode = nil
  var checkedTail: PNode = nil
  var semStatus = tsOk
  var semErrMsg = ""

  try:
    if prefix != nil:
      prePass(c, prefix)
      checkedPrefix = semWithPContext(c, prefix)
    if conf.errorCounter == cp.errorCounter and tailExpr != nil:
      checkedTail = semExprWithPContext(c, tailExpr)
  except ERecoverableError:
    semStatus = tsCompileError
  except VmMemLimitError as e:
    semStatus = tsMemoryLimit
    semErrMsg = e.msg
  except VmStepLimitError as e:
    semStatus = tsStepLimit
    semErrMsg = e.msg
  except CatchableError as e:
    semStatus = tsCompileError
    semErrMsg = e.msg
  except Defect as e:
    semStatus = tsInternalError
    semErrMsg = $e.name & ": " & e.msg

  if semStatus != tsOk or conf.errorCounter > cp.errorCounter:
    let st = if semStatus != tsOk: semStatus else: tsCompileError
    ensureErrorDiag(semErrMsg)
    restoreCheckpoint(c, vmCtx, cp)
    resetVmTransientState()
    return TurnResult(
      status: st,
      diagnostics: cap.diags,
      vmHeapBytes: vmCtx.mem.bytesInUse,
      stepsExecuted: vmCtx.stepCount
    )

  # 4. Static effect analysis & policy gate BEFORE committing or running VM code.
  var effects = TurnEffects()
  var policyAllowed = true
  var policyStatus = tsOk
  var policyErrMsg = ""
  try:
    effects = queryTurnEffects(c, mainMod, checkedPrefix, checkedTail)
    let checkedAst = combineCheckedAst(checkedPrefix, checkedTail)
    if s.effectPolicy != nil:
      policyAllowed = s.effectPolicy(effects, checkedAst)
  except VmMemLimitError as e:
    policyStatus = tsMemoryLimit
    policyErrMsg = e.msg
  except VmStepLimitError as e:
    policyStatus = tsStepLimit
    policyErrMsg = e.msg
  except CatchableError as e:
    policyStatus = tsInternalError
    policyErrMsg = e.msg
  except Defect as e:
    policyStatus = tsInternalError
    policyErrMsg = $e.name & ": " & e.msg

  if policyStatus != tsOk:
    ensureErrorDiag(policyErrMsg)
    restoreCheckpoint(c, vmCtx, cp)
    resetVmTransientState()
    return TurnResult(
      status: policyStatus,
      diagnostics: cap.diags,
      effects: effects,
      vmHeapBytes: vmCtx.mem.bytesInUse,
      stepsExecuted: vmCtx.stepCount
    )

  if not policyAllowed:
    restoreCheckpoint(c, vmCtx, cp)
    resetVmTransientState()
    return TurnResult(
      status: tsPolicyBlocked,
      diagnostics: cap.diags,
      effects: effects,
      vmHeapBytes: vmCtx.mem.bytesInUse,
      stepsExecuted: vmCtx.stepCount
    )

  # 5. Commit turn scope into topLevelScope (with shadowing).
  #    From this point on, turn execution begins: any runtime mutations performed
  #    before an exception/limit/defect stay live and inspectable (no fake runtime
  #    rollback and no session poisoning).
  commitTurnScope(c, turnScope)

  # 6. Execute in VM with stdout capture and honest, non-poisoning error containment.
  let prevWritelnHook = conf.writelnHook
  cap.stdoutLines.setLen(0)
  cap.capturingStdout = true
  conf.writelnHook = proc (output: string) {.gcsafe.} =
    if cap.capturingStdout:
      cap.stdoutLines.add output

  defer:
    cap.capturingStdout = false
    conf.writelnHook = prevWritelnHook

  setupGlobalCtx(mainMod, graph, idgen)
  resetVmTransientState()

  let errCountBeforeExec = conf.errorCounter
  var runtimeStatus = tsOk
  var runtimeErrMsg = ""
  var valNode: PNode = nil

  try:
    if checkedPrefix != nil and checkedPrefix.kind != nkEmpty:
      discard interpreterCode(vmCtx, checkedPrefix)
    if conf.errorCounter == errCountBeforeExec and
        checkedTail != nil and checkedTail.kind != nkEmpty:
      valNode = evalExpr(vmCtx, checkedTail)
  except VmMemLimitError as e:
    runtimeStatus = tsMemoryLimit
    runtimeErrMsg = e.msg
  except VmStepLimitError as e:
    runtimeStatus = tsStepLimit
    runtimeErrMsg = e.msg
  except CatchableError as e:
    runtimeStatus = tsRuntimeError
    runtimeErrMsg = e.msg
  except Defect as e:
    runtimeStatus = tsInternalError
    runtimeErrMsg = $e.name & ": " & e.msg
  finally:
    # Always reset transient VM exception/budget/error-sync state so turn N+1
    # executes cleanly without poisoning the session, even after an unhandled
    # exception, memory ceiling, loop/call limit, or host defect.
    resetVmTransientState()

  if runtimeStatus != tsOk or conf.errorCounter > errCountBeforeExec:
    let st = if runtimeStatus != tsOk: runtimeStatus else: tsRuntimeError
    # On unhandled runtime exceptions (`tsRuntimeError`), undo newly committed
    # turn-local symbol bindings (e.g. `let x = failingCall()`) so zero-initialized
    # uninitialized bindings never poison future turns, while preserving mutations
    # to pre-existing globals (and keeping `tsStepLimit`/`tsMemoryLimit` locals
    # live and inspectable).
    if st == tsRuntimeError:
      rollbackTurnBindings(c, cp)
    # Strip VM stack-trace lines appended right before bailout from stdoutBuf.
    var cutAt = -1
    for i in countdown(cap.stdoutLines.len - 1, 0):
      if cap.stdoutLines[i] == StackTraceBanner:
        cutAt = i
        break
    if cutAt >= 0:
      cap.stdoutLines.setLen(cutAt)

    # Ensure at least one Error diagnostic is present if an exception/defect
    # escaped without firing structuredErrorHook.
    ensureErrorDiag(runtimeErrMsg)

    # Restore error counters so subsequent turns are not skipped by interpreterCode
    # or aborted by errorMax.
    conf.errorCounter = errCountBeforeExec
    conf.exitcode = 0'i8
    vmCtx.oldErrorCount = conf.errorCounter

    var outBuf = ""
    for line in cap.stdoutLines:
      outBuf.add line
      outBuf.add '\n'

    return TurnResult(
      status: st,
      stdoutBuf: outBuf,
      diagnostics: cap.diags,
      effects: effects,
      vmHeapBytes: vmCtx.mem.bytesInUse,
      stepsExecuted: vmCtx.stepCount
    )

  var outBuf = ""
  for line in cap.stdoutLines:
    outBuf.add line
    outBuf.add '\n'

  result = TurnResult(
    status: tsOk,
    stdoutBuf: outBuf,
    diagnostics: cap.diags,
    effects: effects,
    vmHeapBytes: vmCtx.mem.bytesInUse,
    stepsExecuted: vmCtx.stepCount
  )

  if checkedTail != nil and checkedTail.typ != nil and
      not isEmptyType(checkedTail.typ) and
      valNode != nil and valNode.kind != nkEmpty:
    result.hasValue = true
    result.valueNode = valNode
    result.valueType = checkedTail.typ
    result.valueTypeStr = typeToString(checkedTail.typ)

proc selectProc*(s: ReplSession; name: string): PSym =
  ## Looks up the newest live top-level `proc`/`func` symbol named `name` in
  ## the REPL session (exact match preferred, Nim style-insensitive fallback).
  ## Returns `nil` if not found.
  requireSession(s)
  if name.len == 0:
    return nil
  var styleMatch: PSym = nil
  var scope = s.semantic.currentScope
  while scope != nil:
    for sym in scope.symbols:
      if sym.kind notin {skProc, skFunc}: continue
      if sfGenSym in sym.flags: continue
      if sym.name.s == name:
        return sym
      if styleMatch == nil and cmpIgnoreStyle(sym.name.s, name) == 0:
        styleMatch = sym
    if scope == s.semantic.moduleScope:
      break
    scope = scope.parent
  styleMatch

proc callProc*(s: ReplSession; prc: PSym; args: openArray[PNode] = @[]): TurnResult =
  ## Invokes a compiled VM proc directly (`vm.execProc`) with full step-limit,
  ## memory-limit, exception, defect, stdout, and diagnostic containment —
  ## bypassing parsing and semantic analysis for low-latency host-to-VM calls.
  requireSession(s)
  if prc == nil:
    return TurnResult(
      status: tsRuntimeError,
      diagnostics: @[ReplDiagnostic(
        severity: Severity.Error,
        file: s.scriptName,
        line: 0,
        col: 0,
        msg: "callProc: nil routine symbol"
      )]
    )

  let graph = s.interp.getGraph()
  let conf = graph.config
  let mainMod = s.interp.getMainModule()
  let idgen = s.interp.getIdgen()
  let vmCtx = PCtx(graph.vm)
  let cap = s.capture

  cap.diags.setLen(0)
  cap.stdoutLines.setLen(0)
  cap.capturingDiags = true
  defer:
    cap.capturingDiags = false

  proc ensureErrorDiag(fallbackMsg: string) =
    var hasErrDiag = false
    for d in cap.diags:
      if d.severity == Severity.Error:
        hasErrDiag = true
        break
    if not hasErrDiag and fallbackMsg.len > 0:
      cap.diags.add ReplDiagnostic(
        severity: Severity.Error,
        file: s.scriptName,
        line: 0,
        col: 0,
        msg: fallbackMsg
      )

  proc resetVmTransientState() =
    if vmCtx != nil:
      vmCtx.currentExceptionA = 0
      vmCtx.currentExceptionB = 0
      vmCtx.exceptionInstr = 0
      vmCtx.loopIterations = conf.maxLoopIterationsVM
      vmCtx.callDepth = conf.maxCallDepthVM
      vmCtx.maxSteps = s.maxStepsVal
      vmCtx.oldErrorCount = conf.errorCounter

  let prevWritelnHook = conf.writelnHook
  cap.capturingStdout = true
  conf.writelnHook = proc (output: string) {.gcsafe.} =
    if cap.capturingStdout:
      cap.stdoutLines.add output
  defer:
    cap.capturingStdout = false
    conf.writelnHook = prevWritelnHook

  setupGlobalCtx(mainMod, graph, idgen)
  resetVmTransientState()
  if vmCtx != nil:
    vmCtx.stepCount = 0

  let errCountBeforeExec = conf.errorCounter
  var runtimeStatus = tsOk
  var runtimeErrMsg = ""
  var valNode: PNode = nil

  try:
    valNode = vm.execProc(vmCtx, prc, args)
  except VmMemLimitError as e:
    runtimeStatus = tsMemoryLimit
    runtimeErrMsg = e.msg
  except VmStepLimitError as e:
    runtimeStatus = tsStepLimit
    runtimeErrMsg = e.msg
  except CatchableError as e:
    runtimeStatus = tsRuntimeError
    runtimeErrMsg = e.msg
  except Defect as e:
    runtimeStatus = tsInternalError
    runtimeErrMsg = $e.name & ": " & e.msg
  finally:
    resetVmTransientState()

  if runtimeStatus != tsOk or conf.errorCounter > errCountBeforeExec:
    let st = if runtimeStatus != tsOk: runtimeStatus else: tsRuntimeError
    var cutAt = -1
    for i in countdown(cap.stdoutLines.len - 1, 0):
      if cap.stdoutLines[i] == StackTraceBanner:
        cutAt = i
        break
    if cutAt >= 0:
      cap.stdoutLines.setLen(cutAt)
    ensureErrorDiag(runtimeErrMsg)
    conf.errorCounter = errCountBeforeExec
    conf.exitcode = 0'i8
    if vmCtx != nil:
      vmCtx.oldErrorCount = conf.errorCounter
    var outBuf = ""
    for line in cap.stdoutLines:
      outBuf.add line
      outBuf.add '\n'
    return TurnResult(
      status: st,
      stdoutBuf: outBuf,
      diagnostics: cap.diags,
      vmHeapBytes: if vmCtx != nil: vmCtx.mem.bytesInUse else: 0,
      stepsExecuted: if vmCtx != nil: vmCtx.stepCount else: 0
    )

  var outBuf = ""
  for line in cap.stdoutLines:
    outBuf.add line
    outBuf.add '\n'

  let retTyp =
    if prc.typ != nil and prc.typ.len > 0: prc.typ.returnType
    else: nil

  result = TurnResult(
    status: tsOk,
    stdoutBuf: outBuf,
    diagnostics: cap.diags,
    vmHeapBytes: if vmCtx != nil: vmCtx.mem.bytesInUse else: 0,
    stepsExecuted: if vmCtx != nil: vmCtx.stepCount else: 0
  )
  if retTyp != nil and not isEmptyType(retTyp) and
      valNode != nil and valNode.kind != nkEmpty:
    result.hasValue = true
    result.valueNode = valNode
    result.valueType = retTyp
    result.valueTypeStr = typeToString(retTyp)

proc symKindLabel(k: TSymKind): string =
  case k
  of skVar: "var"
  of skLet: "let"
  of skConst: "const"
  of skProc: "proc"
  of skFunc: "func"
  of skMethod: "method"
  of skIterator: "iterator"
  of skConverter: "converter"
  of skType: "type"
  of skTemplate: "template"
  of skMacro: "macro"
  else: $k

proc listBindings*(s: ReplSession): seq[tuple[name, kind, typ: string]] =
  ## Walks active top-level bindings and returns the newest-shadowed binding
  ## per name/overload (variables, constants, procs, types, templates, macros).
  requireSession(s)
  result = @[]
  const VisibleKinds = {
    skVar, skLet, skConst,
    skProc, skFunc, skMethod, skIterator, skConverter,
    skType, skTemplate, skMacro
  }
  var seen = initTable[string, int]()
  var scope = s.semantic.currentScope
  while scope != nil and scope != s.semantic.moduleScope:
    for sym in scope.symbols:
      if sym.kind notin VisibleKinds: continue
      if sfGenSym in sym.flags: continue
      if sym.name.s.len == 0 or sym.name.s[0] == ':': continue
      let kindStr = symKindLabel(sym.kind)
      let typStr = if sym.typ != nil: typeToString(sym.typ) else: ""
      let key =
        if sym.kind in OverloadableSyms: sym.name.s & "\0" & kindStr & "\0" & typStr
        else: sym.name.s
      if not seen.hasKey(key):
        seen[key] = result.len
        result.add (name: sym.name.s, kind: kindStr, typ: typStr)
    scope = scope.parent

  result.sort(proc (a, b: tuple[name, kind, typ: string]): int =
    result = cmp(a.name, b.name)
    if result == 0: result = cmp(a.kind, b.kind)
    if result == 0: result = cmp(a.typ, b.typ)
  )

proc enumFieldName(t: PType; val: BiggestInt): string =
  if t != nil and t.n != nil:
    for f in t.n:
      if f.kind == nkSym and f.sym.position == val:
        return f.sym.name.s
  result = $val

proc formatScalar(n: PNode; t: PType; maxChars: int): string =
  let baseType = if t != nil: t.skipTypes(abstractRange) else: nil
  case n.kind
  of nkNilLit:
    result = "nil"
  of nkCharLit..nkUInt64Lit:
    if baseType != nil:
      case baseType.kind
      of tyBool:
        result = if n.intVal != 0: "true" else: "false"
      of tyChar:
        let ch = chr(int(n.intVal and 0xFF))
        result = "'" & escape($ch, "", "") & "'"
      of tyEnum:
        result = enumFieldName(baseType, n.intVal)
      of tyUInt..tyUInt64:
        result = $cast[uint64](n.intVal)
      else:
        result = $n.intVal
    elif n.kind == nkCharLit:
      let ch = chr(int(n.intVal and 0xFF))
      result = "'" & escape($ch, "", "") & "'"
    else:
      result = $n.intVal
  of nkFloatLit..nkFloat128Lit:
    result = $n.floatVal
  of nkStrLit..nkTripleStrLit:
    let raw = n.strVal
    let budget = max(maxChars, 16)
    let quoted = escape(raw)
    if quoted.len <= budget:
      result = quoted
    else:
      let previewBudget = max(budget - 32, 8)
      var preview = ""
      var shownRaw = 0
      for ch in raw:
        let piece = escape($ch, "", "")
        if preview.len + piece.len > previewBudget:
          break
        preview.add piece
        inc shownRaw
      let remaining = raw.len - shownRaw
      result = "\"" & preview & "...\" (" & $remaining & " more chars, len=" & $raw.len & ")"
  of nkSym:
    result = n.sym.name.s
  else:
    result = renderTree(n)

proc pragmaNodeHasSecret(n: PNode): bool =
  if n == nil:
    return false
  for i in 0 ..< n.safeLen:
    let it = n[i]
    let callee = if it.kind in nkPragmaCallKinds and it.len > 0: it[0] else: it
    case callee.kind
    of nkSym:
      if cmpIgnoreStyle(callee.sym.name.s, "secret") == 0:
        return true
    of nkIdent:
      if cmpIgnoreStyle(callee.ident.s, "secret") == 0:
        return true
    of nkOpenSymChoice, nkClosedSymChoice:
      if callee.len > 0 and callee[0].kind == nkSym and
          cmpIgnoreStyle(callee[0].sym.name.s, "secret") == 0:
        return true
    of nkDotExpr:
      if callee.len >= 2:
        let rhs = callee[1]
        if rhs.kind == nkSym and cmpIgnoreStyle(rhs.sym.name.s, "secret") == 0:
          return true
        elif rhs.kind == nkIdent and cmpIgnoreStyle(rhs.ident.s, "secret") == 0:
          return true
    else:
      discard
  false

proc symHasSecretPragma(s: PSym): bool =
  if s == nil:
    return false
  if s.kind == skField and s.customPragmas != nil and pragmaNodeHasSecret(s.customPragmas):
    return true
  let a = s.ast
  if a == nil:
    return false
  case a.kind
  of nkPragma:
    return pragmaNodeHasSecret(a)
  of nkPragmaExpr:
    return a.len >= 2 and pragmaNodeHasSecret(a[1])
  of nkTypeDef, nkIdentDefs, nkConstDef:
    if a.len > 0 and a[0].kind == nkPragmaExpr and a[0].len >= 2:
      return pragmaNodeHasSecret(a[0][1])
  else:
    discard
  false

proc typeHasSecretPragma(t: PType): bool =
  var cur = t
  var steps = 0
  while cur != nil and steps < 16:
    inc steps
    if cur.sym != nil and symHasSecretPragma(cur.sym):
      return true
    case cur.kind
    of tyGenericInst:
      if cur.len > 0 and cur[0] != nil and cur[0].sym != nil and
          symHasSecretPragma(cur[0].sym):
        return true
      if cur.len > 0:
        cur = cur[cur.len - 1]
      else:
        break
    of tyAlias, tyDistinct, tyRef, tyPtr, tySink, tyLent, tyVar, tyOwned, tyRange:
      if cur.len > 0:
        cur = cur[cur.len - 1]
      else:
        break
    else:
      break
  false

proc formatValueAux(n: PNode; t: PType; maxItems, maxChars, depth: int): string =
  if n == nil or n.kind == nkEmpty:
    return ""
  if typeHasSecretPragma(t) or (n.typ != nil and typeHasSecretPragma(n.typ)):
    return "[redacted]"
  if depth > 6:
    return "..."

  let effType =
    if t != nil: t.skipTypes(abstractInst + {tyRange})
    elif n.typ != nil: n.typ.skipTypes(abstractInst + {tyRange})
    else: nil

  case n.kind
  of nkNilLit, nkCharLit..nkUInt64Lit, nkFloatLit..nkFloat128Lit,
     nkStrLit..nkTripleStrLit, nkSym:
    return formatScalar(n, effType, maxChars)
  of nkBracket:
    let isSeq = effType != nil and effType.kind == tySequence
    let elemType =
      if effType != nil and effType.kind in {tySequence, tyArray, tyOpenArray}:
        effType.elementType
      else: nil
    let total = n.len
    let limit = min(total, max(maxItems, 0))
    var parts: seq[string] = @[]
    var used = if isSeq: 2 else: 1
    var shown = 0
    for i in 0 ..< limit:
      let remBudget = max(maxChars - used - 24, 24)
      let itemStr = formatValueAux(n[i], elemType, maxItems, remBudget, depth + 1)
      if shown > 0 and used + 2 + itemStr.len + 24 > maxChars:
        break
      parts.add itemStr
      used += itemStr.len + (if shown > 0: 2 else: 0)
      inc shown
    let omitted = total - shown
    result = if isSeq: "@[" else: "["
    result.add parts.join(", ")
    if omitted > 0:
      if parts.len > 0: result.add ", "
      result.add "... (" & $omitted & " more)"
    result.add "]"
    if omitted > 0:
      result.add " (len=" & $total & ")"
  of nkCurly:
    let elemType =
      if effType != nil and effType.kind == tySet: effType.elementType
      else: nil
    let total = n.len
    let limit = min(total, max(maxItems, 0))
    var parts: seq[string] = @[]
    var used = 1
    var shown = 0
    for i in 0 ..< limit:
      let ch = n[i]
      let itemStr =
        if ch.kind == nkRange and ch.len == 2:
          formatValueAux(ch[0], elemType, maxItems, maxChars div 2, depth + 1) &
          ".." & formatValueAux(ch[1], elemType, maxItems, maxChars div 2, depth + 1)
        else:
          formatValueAux(ch, elemType, maxItems, maxChars div 2, depth + 1)
      if shown > 0 and used + 2 + itemStr.len + 24 > maxChars:
        break
      parts.add itemStr
      used += itemStr.len + (if shown > 0: 2 else: 0)
      inc shown
    let omitted = total - shown
    result = "{" & parts.join(", ")
    if omitted > 0:
      if parts.len > 0: result.add ", "
      result.add "... (" & $omitted & " more)"
    result.add "}"
  of nkTupleConstr, nkPar:
    let total = n.len
    let limit = min(total, max(maxItems, 0))
    var parts: seq[string] = @[]
    var used = 1
    var shown = 0
    for i in 0 ..< limit:
      let ch = n[i]
      let remBudget = max(maxChars - used - 24, 24)
      var itemStr: string
      if ch.kind == nkExprColonExpr and ch.len == 2:
        let fieldName = if ch[0].kind == nkSym: ch[0].sym.name.s else: renderTree(ch[0])
        let fieldType =
          if effType != nil and effType.kind == tyTuple and i < effType.len: effType[i]
          else: ch[1].typ
        itemStr = fieldName & ": " & formatValueAux(ch[1], fieldType, maxItems, remBudget, depth + 1)
      else:
        let fieldType =
          if effType != nil and effType.kind == tyTuple and i < effType.len: effType[i]
          else: ch.typ
        let valStr = formatValueAux(ch, fieldType, maxItems, remBudget, depth + 1)
        if effType != nil and effType.kind == tyTuple and effType.n != nil and
            i < effType.n.len and effType.n[i].kind == nkSym:
          itemStr = effType.n[i].sym.name.s & ": " & valStr
        else:
          itemStr = valStr
      if shown > 0 and used + 2 + itemStr.len + 24 > maxChars:
        break
      parts.add itemStr
      used += itemStr.len + (if shown > 0: 2 else: 0)
      inc shown
    let omitted = total - shown
    result = "(" & parts.join(", ")
    if total == 1 and omitted == 0 and (effType == nil or effType.n == nil):
      result.add ","
    if omitted > 0:
      if parts.len > 0: result.add ", "
      result.add "... (" & $omitted & " more)"
    result.add ")"
  of nkObjConstr:
    let objType =
      if effType != nil: effType.skipTypes(skipPtrs + abstractInst)
      else: nil
    let typeName =
      if objType != nil and objType.sym != nil: objType.sym.name.s
      elif effType != nil: typeToString(effType)
      else: "object"
    let total = max(n.len - 1, 0)
    let limit = min(total, max(maxItems, 0))
    var parts: seq[string] = @[]
    var used = typeName.len + 2
    var shown = 0
    for i in 1 .. limit:
      let ch = n[i]
      let remBudget = max(maxChars - used - 24, 24)
      let itemStr =
        if ch.kind == nkExprColonExpr and ch.len == 2:
          let fieldSym = if ch[0].kind == nkSym: ch[0].sym else: nil
          let fieldName = if fieldSym != nil: fieldSym.name.s else: renderTree(ch[0])
          let fieldType = if fieldSym != nil: fieldSym.typ else: ch[1].typ
          if symHasSecretPragma(fieldSym) or typeHasSecretPragma(fieldType):
            fieldName & ": [redacted]"
          else:
            fieldName & ": " & formatValueAux(ch[1], fieldType, maxItems, remBudget, depth + 1)
        else:
          formatValueAux(ch, ch.typ, maxItems, remBudget, depth + 1)
      if shown > 0 and used + 2 + itemStr.len + 24 > maxChars:
        break
      parts.add itemStr
      used += itemStr.len + (if shown > 0: 2 else: 0)
      inc shown
    let omitted = total - shown
    result = typeName & "(" & parts.join(", ")
    if omitted > 0:
      if parts.len > 0: result.add ", "
      result.add "... (" & $omitted & " more)"
    result.add ")"
  else:
    result = renderTree(n)

proc formatValueBudgeted*(n: PNode; t: PType; maxItems = 10; maxChars = 1500): string =
  ## Formats a VM-materialized `PNode` value cleanly under strict item and
  ## character budgets so large values never overwhelm an agent context window.
  result = formatValueAux(n, t, maxItems, maxChars, 0)
  if maxChars > 0 and result.len > maxChars:
    if maxChars <= 3:
      result = result[0 ..< maxChars]
    else:
      const suffix = "... (truncated)"
      if maxChars > suffix.len + 4:
        result = result[0 ..< (maxChars - suffix.len)] & suffix
      else:
        result = result[0 ..< (maxChars - 3)] & "..."

proc formatSymEffects(sym: PSym): string =
  if sym == nil or sym.kind notin {skProc, skFunc, skMethod, skIterator, skConverter}:
    return ""
  if sym.typ == nil or sym.typ.n == nil or sym.typ.n.len == 0:
    return ""
  let effNode = sym.typ.n[0]
  if effNode == nil or effNode.kind != nkEffectList or effNode.len < effectListLen:
    return ""
  var te = TurnEffects()
  collectEffects(effNode, false, te)
  var parts: seq[string] = @[]
  let excNode = effNode[exceptionEffects]
  if te.raises.len > 0:
    parts.add "raises: [" & te.raises.join(", ") & "]"
  elif excNode != nil and excNode.kind != nkEmpty:
    parts.add "raises: []"
  let tagsNode = effNode[tagEffects]
  if te.tags.len > 0:
    parts.add "tags: [" & te.tags.join(", ") & "]"
  elif tagsNode != nil and tagsNode.kind != nkEmpty:
    parts.add "tags: []"
  result = parts.join(", ")

proc formatSymValue(vmCtx: PCtx; sym: PSym; maxItems, maxChars: int): string =
  result = ""
  if sym == nil:
    return ""
  if symHasSecretPragma(sym) or typeHasSecretPragma(sym.typ):
    return "[redacted]"
  try:
    case sym.kind
    of skVar, skLet:
      if sfGlobal in sym.flags and vmCtx != nil and vmCtx.globalAddrs.hasKey(sym.itemId):
        let vnode = vm.getGlobalValue(vmCtx, sym)
        if vnode != nil and vnode.kind != nkEmpty:
          result = formatValueBudgeted(vnode, sym.typ, maxItems = maxItems, maxChars = maxChars)
    of skConst:
      let constVal =
        if sym.astdef != nil and sym.astdef.kind != nkEmpty: sym.astdef
        elif sym.typ != nil and sym.typ.n != nil and sym.typ.n.kind != nkEmpty: sym.typ.n
        else: nil
      if constVal != nil:
        result = formatValueBudgeted(constVal, sym.typ, maxItems = maxItems, maxChars = maxChars)
    else:
      result = ""
  except CatchableError, Defect:
    result = "<unavailable>"

proc buildSymbolInfo(vmCtx: PCtx; sym: PSym; maxItems, maxChars: int): ReplSymbolInfo =
  let kindStr = symKindLabel(sym.kind)
  let typStr =
    try:
      if sym.typ != nil: typeToString(sym.typ) else: ""
    except CatchableError, Defect:
      ""
  let effStr =
    try:
      formatSymEffects(sym)
    except CatchableError, Defect:
      ""
  result = ReplSymbolInfo(
    found: true,
    name: sym.name.s,
    kind: kindStr,
    typeRepr: typStr,
    valueRepr: formatSymValue(vmCtx, sym, maxItems, maxChars),
    effectsRepr: effStr
  )

proc listSymbols*(s: ReplSession; maxItems = 8; maxChars = 256): seq[ReplSymbolInfo] =
  ## Introspects all live user-defined symbols in the REPL session (excluding
  ## compiler/system internals), including bounded live value previews for
  ## runtime globals/constants and effect summaries for routines.
  requireSession(s)
  result = @[]
  const VisibleKinds = {
    skVar, skLet, skConst,
    skProc, skFunc, skMethod, skIterator, skConverter,
    skType, skTemplate, skMacro
  }
  let vmCtx = PCtx(s.interp.getGraph().vm)
  var seen = initTable[string, int]()
  var scope = s.semantic.currentScope
  while scope != nil and scope != s.semantic.moduleScope:
    for sym in scope.symbols:
      if sym.kind notin VisibleKinds: continue
      if sfGenSym in sym.flags: continue
      if sym.name.s.len == 0 or sym.name.s[0] == ':': continue
      let kindStr = symKindLabel(sym.kind)
      let typStr =
        try:
          if sym.typ != nil: typeToString(sym.typ) else: ""
        except CatchableError, Defect:
          ""
      let key =
        if sym.kind in OverloadableSyms: sym.name.s & "\0" & kindStr & "\0" & typStr
        else: sym.name.s
      if not seen.hasKey(key):
        seen[key] = result.len
        result.add buildSymbolInfo(vmCtx, sym, maxItems, maxChars)
    scope = scope.parent

  result.sort(proc (a, b: ReplSymbolInfo): int =
    result = cmp(a.name, b.name)
    if result == 0: result = cmp(a.kind, b.kind)
    if result == 0: result = cmp(a.typeRepr, b.typeRepr)
  )

proc inspectSymbol*(s: ReplSession; name: string;
                    maxItems = 12; maxChars = 1024): ReplSymbolInfo =
  ## Inspects a single live user-defined symbol in the REPL session by exact
  ## name (falling back to Nim style-insensitive match). Returns a
  ## `ReplSymbolInfo` with `found == false` if not present.
  requireSession(s)
  if name.len == 0:
    return ReplSymbolInfo(found: false)
  const VisibleKinds = {
    skVar, skLet, skConst,
    skProc, skFunc, skMethod, skIterator, skConverter,
    skType, skTemplate, skMacro
  }
  let vmCtx = PCtx(s.interp.getGraph().vm)
  var styleMatch: PSym = nil
  var scope = s.semantic.currentScope
  while scope != nil and scope != s.semantic.moduleScope:
    for sym in scope.symbols:
      if sym.kind notin VisibleKinds: continue
      if sfGenSym in sym.flags: continue
      if sym.name.s.len == 0 or sym.name.s[0] == ':': continue
      if sym.name.s == name:
        return buildSymbolInfo(vmCtx, sym, maxItems, maxChars)
      if styleMatch == nil and cmpIgnoreStyle(sym.name.s, name) == 0:
        styleMatch = sym
    scope = scope.parent
  if styleMatch != nil:
    return buildSymbolInfo(vmCtx, styleMatch, maxItems, maxChars)
  ReplSymbolInfo(found: false)

proc destroyReplSession*(s: ReplSession) =
  ## Releases the underlying VM interpreter, semantic context, and hooks.
  if s == nil or s.destroyed:
    return
  s.destroyed = true
  let interp = s.interp
  s.semantic = nil
  s.effectPolicy = nil
  s.sourceProvider = nil
  s.routines.setLen(0)
  s.capture = nil
  s.interp = nil
  if interp != nil:
    destroyInterpreter(interp)


type
  StmtScanStatus* = enum
    ssIncomplete   ## Buffer ended before a top-level statement completed
    ssComplete     ## One complete top-level statement parsed cleanly
    ssSyntaxError  ## Syntax error occurred before EOF (not merely truncated)

  StmtScanResult* = object
    status*: StmtScanStatus
    endByte*: int          ## Exact byte index in `src` where the statement ends (after `;` if flushed)
    flushedBySemi*: bool   ## True when terminated by zero-lookahead `;`
    nodeKind*: string      ## Parsed AST node kind (e.g. "nkIfStmt", "nkProcDef")
    errorMsg*: string

  BarrierStream = ref object of TLLStream
    payload: string
    pos: int
    crossedEof: bool

proc barrierRead(s: PLLStream; buf: pointer; bufLen: int): int =
  let bs = BarrierStream(s)
  if bs.pos < bs.payload.len:
    let avail = min(bufLen, bs.payload.len - bs.pos)
    copyMem(buf, unsafeAddr bs.payload[bs.pos], avail)
    bs.pos += avail
    return avail
  bs.crossedEof = true
  return 0

proc lineColToOffset(src: string; line, col: int): int =
  var curLine = 1
  var i = 0
  while i < src.len and curLine < line:
    if src[i] == '\r':
      inc i
      if i < src.len and src[i] == '\n': inc i
      inc curLine
    elif src[i] == '\n':
      inc i
      inc curLine
    else:
      inc i
  result = min(src.len, i + max(0, col))

proc scanTopLevelStmt*(src: string; filename = "stream.nim"): StmtScanResult =
  ## Compiler-exact streaming top-level statement boundary scanner backed by
  ## `compiler/parser.parseTopLevelStmt` and zero-lookahead semicolon flushing.
  ## Returns `ssComplete` with exact `endByte` as soon as a top-level statement
  ## is terminated by `;` (without reading past `;`) or sealed by a following
  ## top-level token, `ssIncomplete` when more bytes are needed, and
  ## `ssSyntaxError` only when an error occurs strictly before EOF.
  if src.len == 0:
    return StmtScanResult(status: ssIncomplete)
  let cache = newIdentCache()
  let conf = newConfigRef()
  let stream = BarrierStream(
    kind: llsStdIn,
    repl: barrierRead,
    payload: src,
    pos: 0,
    crossedEof: false
  )
  conf.m.errorOutputs = {}
  conf.errorMax = high(int)
  var firstErr = ""
  var firstErrAtEof = false
  conf.structuredErrorHook = proc(config: ConfigRef; info: TLineInfo;
                                  msg: string; severity: Severity) {.closure, gcsafe.} =
    if severity == Severity.Error and firstErr.len == 0:
      firstErr = msg
      firstErrAtEof = stream.crossedEof or
        (lineColToOffset(src, int(info.line), int(info.col)) >= src.len)

  var p: Parser
  openParser(p, AbsoluteFile(filename), stream, cache, conf)
  defer: closeParser(p)
  var n: PNode = nil
  try:
    n = parseTopLevelStmt(p)
  except ERecoverableError:
    discard

  if conf.errorCounter > 0 or firstErr.len > 0:
    if firstErrAtEof or stream.crossedEof or p.tok.tokType == tkEof:
      return StmtScanResult(status: ssIncomplete, errorMsg: firstErr)
    return StmtScanResult(status: ssSyntaxError, errorMsg: firstErr)

  if n == nil or n.kind == nkEmpty:
    return StmtScanResult(status: ssIncomplete)

  if p.tok.tokType == tkSemiColon and not stream.crossedEof:
    let endByte = min(src.len, lineColToOffset(src, p.tok.line, p.tok.col) + 1)
    return StmtScanResult(
      status: ssComplete,
      endByte: endByte,
      flushedBySemi: true,
      nodeKind: $n.kind
    )

  if p.tok.tokType != tkEof and not stream.crossedEof:
    let endByte = lineColToOffset(src, p.tok.line, p.tok.col)
    return StmtScanResult(
      status: ssComplete,
      endByte: endByte,
      flushedBySemi: false,
      nodeKind: $n.kind
    )

  StmtScanResult(status: ssIncomplete)
