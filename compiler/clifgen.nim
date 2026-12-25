#
#
#           The Nim Compiler
#        (c) Copyright 2026 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Nim AST -> `NCLF` v1 Cranelift IR code generator (`--backend:cranelift`).
## Consumes post-`transf`, post-`injectdestructors` AST (`--mm:orc`, `--exceptions:goto`),
## emits `NCLF` v1 binary IR via `clifir`, generates hybrid C shims on demand for
## `{.header.}` / C-macro imports, and invokes `nimclif` (AOT or JIT).

import std/[tables, sets, intsets, strutils, os, osproc, sequtils]
import
  ast, astalgo, types, options, msgs, lineinfos, idents, modulegraphs,
  magicsys, transf, injectdestructors, cgmeth, lambdalifting,
  sighashes, int128, extccomp, trees, wordrecg, pushpoppragmas,
  clifir, clifabi

import ../dist/checksums/src/checksums/[md5, sha1]

when defined(nimPreviewSlimSystem):
  import std/[syncio, assertions]

const
  NimStrLitFlag* = 1'i64 shl 62

type
  LocalKind = enum
    lkVar        ## Scalar local stored in Cranelift SSA variable
    lkSlot       ## Aggregate or address-taken local stored in stack slot
    lkPtr        ## Pointer parameter (tyVar / tyLent / akMemory param)
    lkOpenArray  ## Expanded openArray/varargs param (ptrVar, lenVar)

  LocalInfo = object
    kind: LocalKind
    varId: ClifVar
    lenVarId: ClifVar
    slotId: ClifSlot
    typ: PType
    layout: TypeLayout

  ValKind = enum
    vrVoid
    vrScalar
    vrPair
    vrMem

  ValRep = object
    kind: ValKind
    val: ClifVal      ## vrScalar value, or vrMem address
    v0, v1: ClifVal   ## vrPair register pair (v1 == InvalidVal if 1-reg struct)
    hasV1: bool
    size: int         ## vrMem size in bytes
    typ: PType
    layout: TypeLayout

  BlockTarget = object
    sym: PSym
    exitBlk: ClifBlock
    finallyDepth: int

  ExcHandler = object
    errBlk: ClifBlock
    finallyDepth: int

  ClifMod* = ref object of PPassContext
    module*: PSym
    topStmts*: seq[PNode]
    finalNode*: PNode
    initFuncId*: FuncId

  ClifGen* = ref object of RootObj
    graph*: ModuleGraph
    config*: ConfigRef
    mainIdgen*: IdGenerator
    ir*: ClifModule
    modules*: seq[ClifMod]
    finishedMods*: seq[ClifMod]
    modMap*: Table[int, ClifMod]
    procDecls*: Table[int, FuncId]
    procSigs*: Table[int, SigId]
    emittedProcs*: IntSet
    worklist*: seq[tuple[sym: PSym, idgen: IdGenerator]]
    globals*: Table[int, DataId]
    strLits*: Table[string, DataId]
    cstrLits*: Table[string, DataId]
    rttiCache*: Table[string, DataId]
    rttiHookCache*: Table[string, FuncId]
    constCounter*: int
    # Hybrid C-shim state
    shimHeaders*: seq[string]
    shimHeaderSet*: HashSet[string]
    shimFuncs*: seq[string]
    shimProcMap*: Table[string, FuncId]
    shimVarGetMap*: Table[int, FuncId]
    shimVarAddrMap*: Table[int, FuncId]
    shimCounter*: int
    hasShims*: bool
    # Well-known runtime globals
    cmdCountData*: DataId
    cmdLineData*: DataId
    programResultData*: DataId
    # Helper external libc FuncIds
    libcFuncs*: Table[string, FuncId]

  ProcCtx = ref object
    g: ClifGen
    f: ClifFunc
    owner: PSym
    idgen: IdGenerator
    retLayout: TypeLayout
    hasSret: bool
    sretVal: ClifVal
    hasEnv: bool
    envVal: ClifVal
    locals: Table[int, LocalInfo]
    addrTaken: IntSet
    blocks: seq[BlockTarget]
    excHandlers: seq[ExcHandler]
    finallyStack: seq[PNode]
    resultSym: PSym
    options: TOptions
    optionsStack: seq[(TOptions, TNoteKinds)]
    inSystemNoExc: bool

# Forward declarations
proc genStmt(p: ProcCtx; n: PNode)
proc genExpr(p: ProcCtx; n: PNode): ValRep
proc genAddr(p: ProcCtx; n: PNode): ClifVal
proc genTry(p: ProcCtx; n: PNode; wantVal: bool): ValRep
proc genCase(p: ProcCtx; n: PNode; wantVal: bool): ValRep
proc declareOrQueueProc(g: ClifGen; s: PSym; idgen: IdGenerator): FuncId
proc getCompilerProcFunc(g: ClifGen; name: string; idgen: IdGenerator): tuple[sym: PSym, fid: FuncId]
proc genTypeInfoV2Data(g: ClifGen; t: PType; info: TLineInfo; idgen: IdGenerator): DataId
proc ensureGlobal(g: ClifGen; s: PSym; idgen: IdGenerator): DataId

# --- Helper constructors ---

proc voidRep(): ValRep {.inline.} =
  ValRep(kind: vrVoid, val: InvalidVal, v0: InvalidVal, v1: InvalidVal)

proc scalarRep(v: ClifVal; t: PType; l: TypeLayout): ValRep {.inline.} =
  ValRep(kind: vrScalar, val: v, v0: InvalidVal, v1: InvalidVal, typ: t, layout: l)

proc pairRep(v0, v1: ClifVal; hasV1: bool; t: PType; l: TypeLayout): ValRep {.inline.} =
  ValRep(kind: vrPair, val: InvalidVal, v0: v0, v1: v1, hasV1: hasV1, typ: t, layout: l)

proc memRep(address: ClifVal; size: int; t: PType; l: TypeLayout): ValRep {.inline.} =
  ValRep(kind: vrMem, val: address, v0: InvalidVal, v1: InvalidVal, size: size, typ: t, layout: l)

proc newClifGen(graph: ModuleGraph): ClifGen =
  let conf = graph.config
  var flags = hfPic
  if optOptimizeSpeed in conf.options or isDefined(conf, "release"):
    flags = flags or hfOptSpeed
  if conf.clifVerify:
    flags = flags or hfVerifyIr
  result = ClifGen(
    graph: graph,
    config: conf,
    ir: newClifModule(flags = flags, arch = archX8664),
    modules: @[],
    finishedMods: @[],
    modMap: initTable[int, ClifMod](),
    procDecls: initTable[int, FuncId](),
    procSigs: initTable[int, SigId](),
    emittedProcs: initIntSet(),
    worklist: @[],
    globals: initTable[int, DataId](),
    strLits: initTable[string, DataId](),
    cstrLits: initTable[string, DataId](),
    rttiCache: initTable[string, DataId](),
    rttiHookCache: initTable[string, FuncId](),
    shimHeaders: @[],
    shimHeaderSet: initHashSet[string](),
    shimFuncs: @[],
    shimProcMap: initTable[string, FuncId](),
    shimVarGetMap: initTable[int, FuncId](),
    shimVarAddrMap: initTable[int, FuncId](),
    cmdCountData: InvalidData,
    cmdLineData: InvalidData,
    programResultData: InvalidData,
    libcFuncs: initTable[string, FuncId]()
  )

proc getClifGen(graph: ModuleGraph): ClifGen =
  if graph.backend == nil:
    graph.backend = newClifGen(graph)
  result = ClifGen(graph.backend)

# --- Little-endian byte packing into seq[byte] ---

proc putLeU16(buf: var seq[byte]; off: int; v: uint16) =
  buf[off] = byte(v and 0xFF'u16)
  buf[off + 1] = byte((v shr 8) and 0xFF'u16)

proc putLeU32(buf: var seq[byte]; off: int; v: uint32) =
  for i in 0 ..< 4:
    buf[off + i] = byte((v shr (i * 8)) and 0xFF'u32)

proc putLeI64(buf: var seq[byte]; off: int; v: int64) =
  let u = cast[uint64](v)
  for i in 0 ..< 8:
    buf[off + i] = byte((u shr (i * 8)) and 0xFF'u64)

# --- String & CString literal emission ---

proc getCStringData(g: ClifGen; s: string): DataId =
  if s in g.cstrLits:
    return g.cstrLits[s]
  var bytes = newSeq[byte](s.len + 1)
  for i in 0 ..< s.len:
    bytes[i] = byte(ord(s[i]))
  bytes[s.len] = 0'u8
  inc g.constCounter
  let name = "__nim_cstr_" & $g.constCounter
  result = g.ir.declareData(name, lkLocal, 0'u8, 1'u32, uint32(bytes.len), bytes)
  g.cstrLits[s] = result

proc getNimStringData(g: ClifGen; s: string): DataId =
  ## Emits rodata NimStrPayload (cap = len | NIM_STRLIT_FLAG, bytes, '\0') and
  ## rodata NimStringV2 ({len, reloc -> payload}).
  if s in g.strLits:
    return g.strLits[s]
  inc g.constCounter
  let idx = g.constCounter
  if s.len == 0:
    let d = g.ir.declareData("__nim_str_" & $idx, lkLocal, dfZeroInit, 8'u32, 16'u32)
    g.strLits[s] = d
    return d
  var payBytes = newSeq[byte](8 + s.len + 1)
  let capVal = int64(s.len) or NimStrLitFlag
  payBytes.putLeI64(0, capVal)
  for i in 0 ..< s.len:
    payBytes[8 + i] = byte(ord(s[i]))
  payBytes[8 + s.len] = 0'u8
  let payId = g.ir.declareData("__nim_strp_" & $idx, lkLocal, 0'u8, 8'u32,
                               uint32(payBytes.len), payBytes)
  var strBytes = newSeq[byte](16)
  strBytes.putLeI64(0, int64(s.len))
  strBytes.putLeI64(8, 0'i64)
  let strId = g.ir.declareData("__nim_str_" & $idx, lkLocal, 0'u8, 8'u32, 16'u32,
                               strBytes, @[ClifReloc(offset: 8'u32, kind: rkDataAddr,
                                                     targetId: payId.uint32, addend: 0'i64)])
  g.strLits[s] = strId
  result = strId

# --- Direct libc helpers ---

proc getLibcFunc(g: ClifGen; name: string; params: openArray[IrType];
                 rets: openArray[IrType]): FuncId =
  if name in g.libcFuncs:
    return g.libcFuncs[name]
  let sigId = g.ir.internSig(params, rets, ccSystemV, 0'u8)
  result = g.ir.declareFunc(name, sigId, lkImport)
  g.libcFuncs[name] = result

# --- Hybrid C-shim generator ---

proc addShimHeader(g: ClifGen; hdr: string) =
  let h = hdr.strip()
  if h.len == 0: return
  let incLine =
    if h[0] == '<' or h[0] == '"': "#include " & h
    else: "#include \"" & h & "\""
  if incLine notin g.shimHeaderSet:
    g.shimHeaderSet.incl incLine
    g.shimHeaders.add incLine

proc addSymHeader(g: ClifGen; s: PSym) =
  if s != nil and s.annex != nil and s.annex.kind == libHeader and s.annex.path != nil:
    if s.annex.path.kind in nkStrKinds:
      g.addShimHeader(s.annex.path.strVal)

proc irToCType(ty: IrType; signed: bool = true): string =
  case ty
  of itVoid: "void"
  of itI8: (if signed: "int8_t" else: "uint8_t")
  of itI16: (if signed: "int16_t" else: "uint16_t")
  of itI32: (if signed: "int32_t" else: "uint32_t")
  of itI64: (if signed: "int64_t" else: "uint64_t")
  of itF32: "float"
  of itF64: "double"

proc nimTypeToCTypeForShim(conf: ConfigRef; t: PType): string =
  if t == nil: return "void"
  let s = t.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
  case s.kind
  of tyVoid, tyEmpty, tyNone: "void"
  of tyBool: "bool"
  of tyChar: "char"
  of tyInt8: "int8_t"
  of tyUInt8: "uint8_t"
  of tyInt16: "int16_t"
  of tyUInt16: "uint16_t"
  of tyInt32: "int32_t"
  of tyUInt32: "uint32_t"
  of tyInt, tyInt64: "int64_t"
  of tyUInt, tyUInt64: "uint64_t"
  of tyFloat32: "float"
  of tyFloat, tyFloat64: "double"
  of tyCstring: "char*"
  of tyPointer, tyPtr, tyRef, tyVar, tyLent, tyProc: "void*"
  of tyEnum:
    let l = classifyType(conf, s)
    irToCType(l.scalarTy, l.isSigned)
  else:
    if s.sym != nil and sfImportc in s.sym.flags:
      let ext = rawExternName(s.sym)
      if not isPatternImportc(ext):
        return ext
    "void*"

proc getShimVarGetter(g: ClifGen; s: PSym): FuncId =
  if s.id in g.shimVarGetMap:
    return g.shimVarGetMap[s.id]
  g.hasShims = true
  g.addSymHeader(s)
  inc g.shimCounter
  let cname = "__nim_clif_vget_" & $g.shimCounter
  let l = classifyType(g.config, s.typ)
  let retIr = if l.kind == akScalar: l.scalarTy else: itI64
  let retC = irToCType(retIr, l.isSigned)
  let ext = rawExternName(s)
  let expr =
    if l.kind == akScalar and s.typ.skipTypes(abstractInst).kind in {tyPointer, tyPtr, tyRef, tyCstring}:
      "(int64_t)(uintptr_t)(" & ext & ")"
    elif l.kind == akScalar:
      "(" & retC & ")(" & ext & ")"
    else:
      "(int64_t)(uintptr_t)&(" & ext & ")"
  g.shimFuncs.add retC & " " & cname & "(void) { return " & expr & "; }"
  let sigId = g.ir.internSig([], [retIr], ccSystemV, 0'u8)
  result = g.ir.declareFunc(cname, sigId, lkImport)
  g.shimVarGetMap[s.id] = result

proc getShimVarAddr(g: ClifGen; s: PSym): FuncId =
  if s.id in g.shimVarAddrMap:
    return g.shimVarAddrMap[s.id]
  g.hasShims = true
  g.addSymHeader(s)
  inc g.shimCounter
  let cname = "__nim_clif_vaddr_" & $g.shimCounter
  let ext = rawExternName(s)
  g.shimFuncs.add "int64_t " & cname & "(void) { return (int64_t)(uintptr_t)&(" & ext & "); }"
  let sigId = g.ir.internSig([], [itI64], ccSystemV, 0'u8)
  result = g.ir.declareFunc(cname, sigId, lkImport)
  g.shimVarAddrMap[s.id] = result

proc getShimProc(g: ClifGen; s: PSym; extraArgTys: openArray[PType]): tuple[
                   fid: FuncId, sig: ClifSig, retLayout: TypeLayout,
                   paramLayouts: seq[TypeLayout], hasSret: bool] =
  var key = $s.id
  for et in extraArgTys:
    let el = classifyType(g.config, et)
    key.add ":" & $ord(el.kind) & ":" & $ord(el.scalarTy) & ":" & $el.size
  let built = buildProcSig(g.config, g.ir, s.typ, false, extraArgTys)
  if key in g.shimProcMap:
    return (g.shimProcMap[key], built.sig, built.retLayout, built.paramLayouts, built.hasSret)

  g.hasShims = true
  g.addSymHeader(s)
  inc g.shimCounter
  let cname = "__nim_clif_shim_" & $g.shimCounter
  let ext = rawExternName(s)

  # Build C parameter list matching built.sig.params
  var cParams: seq[string] = @[]
  var callArgs: seq[string] = @[]
  var pIdx = 0
  if built.hasSret:
    cParams.add "void* _sret"
    inc pIdx

  var formalTypes: seq[PType] = @[]
  let pt = s.typ.skipTypes(abstractInst)
  if pt.kind == tyProc:
    for _, argT in pt.paramTypes:
      formalTypes.add argT
  for et in extraArgTys:
    formalTypes.add et

  for i, argT in formalTypes:
    let al = built.paramLayouts[i]
    let pName = "p" & $i
    case al.kind
    of akVoid:
      discard
    of akScalar:
      let irT = built.sig.params[pIdx]
      inc pIdx
      let cT = irToCType(irT, al.isSigned)
      cParams.add cT & " " & pName
      let baseT = argT.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
      if baseT.kind in {tyPointer, tyPtr, tyRef, tyVar, tyLent, tyCstring, tyProc}:
        let targetCT = nimTypeToCTypeForShim(g.config, argT)
        callArgs.add "(" & targetCT & ")(uintptr_t)" & pName
      elif baseT.kind == tyBool:
        callArgs.add "(" & pName & " != 0)"
      else:
        callArgs.add pName
    of akRegPair:
      if al.isOpenArray:
        cParams.add "void* " & pName & "_ptr"
        cParams.add "int64_t " & pName & "_len"
        pIdx += 2
        callArgs.add pName & "_ptr"
        callArgs.add pName & "_len"
      else:
        for rIdx, rt in al.regTypes:
          cParams.add irToCType(rt, false) & " " & pName & "_" & $rIdx
          inc pIdx
        callArgs.add "(void*)(uintptr_t)" & pName & "_0"
    of akMemory:
      cParams.add "void* " & pName
      inc pIdx
      if al.isArray:
        callArgs.add pName
      else:
        let ct = nimTypeToCTypeForShim(g.config, argT)
        if ct != "void*":
          callArgs.add "*(" & ct & "*)" & pName
        else:
          callArgs.add pName

  # Format call expression (supports plain names and simple '#' pattern substitutions)
  var callExpr = ""
  if isPatternImportc(ext) and '#' in ext:
    var ai = 0
    for ch in ext:
      if ch == '#':
        if ai < callArgs.len:
          callExpr.add callArgs[ai]
          inc ai
        else:
          callExpr.add "0"
      elif ch == '@':
        var rest: seq[string] = @[]
        while ai < callArgs.len:
          rest.add callArgs[ai]
          inc ai
        callExpr.add rest.join(", ")
      else:
        callExpr.add ch
  else:
    callExpr = ext & "(" & callArgs.join(", ") & ")"

  let retC =
    if built.hasSret or built.retLayout.kind == akVoid: "void"
    elif built.retLayout.kind == akScalar: irToCType(built.retLayout.scalarTy, built.retLayout.isSigned)
    else: "void"

  let paramStr = if cParams.len == 0: "void" else: cParams.join(", ")
  var bodyStr = ""
  if built.retLayout.kind == akVoid:
    bodyStr = callExpr & ";"
  elif built.hasSret:
    let ct = nimTypeToCTypeForShim(g.config, pt.returnType)
    if ct != "void*" and ct != "void":
      bodyStr = "*(" & ct & "*)_sret = (" & callExpr & ");"
    else:
      bodyStr = "(void)(" & callExpr & ");"
  elif built.retLayout.kind == akScalar:
    let retBase = pt.returnType.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
    if retBase.kind in {tyPointer, tyPtr, tyRef, tyCstring, tyProc}:
      bodyStr = "return (" & retC & ")(uintptr_t)(" & callExpr & ");"
    else:
      bodyStr = "return (" & retC & ")(" & callExpr & ");"
  else:
    bodyStr = "(void)(" & callExpr & ");"

  g.shimFuncs.add retC & " " & cname & "(" & paramStr & ") { " & bodyStr & " }"
  let fid = g.ir.declareFunc(cname, built.sigId, lkImport)
  g.shimProcMap[key] = fid
  result = (fid, built.sig, built.retLayout, built.paramLayouts, built.hasSret)

# --- Value conversion helpers ---

proc coerceInt(p: ProcCtx; v: ClifVal; toTy: IrType; signed: bool): ClifVal =
  if v == InvalidVal:
    return p.f.emitIConst(toTy, 0)
  let cur = p.f.valType(v)
  if cur == toTy:
    return v
  if cur.isIntIr and toTy.isIntIr:
    return p.f.emitIntCast(v, toTy, signed)
  if cur.isFloatIr and toTy.isIntIr:
    return p.f.emitConvTo(if signed: opFToSInt else: opFToUInt, toTy, v)
  if cur.isIntIr and toTy.isFloatIr:
    return p.f.emitConvTo(if signed: opSIntToF else: opUIntToF, toTy, v)
  if cur == itF32 and toTy == itF64:
    return p.f.emitFPromote(v)
  if cur == itF64 and toTy == itF32:
    return p.f.emitFDemote(v)
  result = v

proc toBoolI8(p: ProcCtx; v: ClifVal): ClifVal =
  if v == InvalidVal: return p.f.emitIConst(itI8, 0)
  let ty = p.f.valType(v)
  if ty == itI8: return v
  let zero = p.f.emitIConst(ty, 0)
  result = p.f.emitICmp(iccNe, v, zero)

proc toScalar(p: ProcCtx; vr: ValRep; targetTy: IrType = itVoid; signed: bool = false): ClifVal =
  var res: ClifVal
  case vr.kind
  of vrScalar:
    res = vr.val
  of vrMem:
    let loadTy =
      if vr.layout.kind == akScalar: vr.layout.scalarTy
      elif targetTy != itVoid: targetTy
      else: intIrForSize(max(1, min(8, vr.size)))
    res = p.f.emitLoad(loadTy, vr.val, 0'i32)
  of vrPair:
    res = vr.v0
  of vrVoid:
    let ty = if targetTy != itVoid: targetTy else: itI64
    res = if ty.isFloatIr:
      (if ty == itF32: p.f.emitF32Const(0.0'f32) else: p.f.emitF64Const(0.0'f64))
    else:
      p.f.emitIConst(ty, 0)
  if targetTy != itVoid and res != InvalidVal and p.f.valType(res) != targetTy:
    res = p.coerceInt(res, targetTy, signed or vr.layout.isSigned)
  result = res

proc toPair(p: ProcCtx; vr: ValRep; layout: TypeLayout): tuple[v0, v1: ClifVal, hasV1: bool] =
  case vr.kind
  of vrPair:
    result = (vr.v0, vr.v1, vr.hasV1)
  of vrMem:
    let r0Ty = if layout.regTypes.len >= 1: layout.regTypes[0] else: itI64
    let v0 = p.f.emitLoad(r0Ty, vr.val, 0'i32)
    if layout.regTypes.len >= 2:
      let v1 = p.f.emitLoad(layout.regTypes[1], vr.val, 8'i32)
      result = (v0, v1, true)
    else:
      result = (v0, InvalidVal, false)
  of vrScalar:
    result = (vr.val, p.f.emitIConst(itI64, 0), layout.regTypes.len >= 2)
  of vrVoid:
    let r0Ty = if layout.regTypes.len >= 1: layout.regTypes[0] else: itI64
    let z0 = if r0Ty == itF32: p.f.emitF32Const(0.0'f32)
             elif r0Ty == itF64: p.f.emitF64Const(0.0'f64)
             else: p.f.emitIConst(r0Ty, 0)
    if layout.regTypes.len >= 2:
      let r1Ty = layout.regTypes[1]
      let z1 = if r1Ty == itF32: p.f.emitF32Const(0.0'f32)
               elif r1Ty == itF64: p.f.emitF64Const(0.0'f64)
               else: p.f.emitIConst(r1Ty, 0)
      result = (z0, z1, true)
    else:
      result = (z0, InvalidVal, false)

proc storeVal(p: ProcCtx; dstAddr: ClifVal; vr: ValRep; layout: TypeLayout) =
  if layout.kind == akVoid: return
  case vr.kind
  of vrVoid:
    let zero = p.f.emitIConst(itI8, 0)
    p.f.emitMemSet(dstAddr, zero, uint32(max(1, layout.size)))
  of vrScalar:
    let v = if layout.kind == akScalar: p.coerceInt(vr.val, layout.scalarTy, layout.isSigned) else: vr.val
    p.f.emitStore(v, dstAddr, 0'i32)
  of vrPair:
    let r0Ty = if layout.regTypes.len >= 1: layout.regTypes[0] else: itI64
    let v0 = p.coerceInt(vr.v0, r0Ty, false)
    p.f.emitStore(v0, dstAddr, 0'i32)
    if vr.hasV1 and layout.regTypes.len >= 2:
      let v1 = p.coerceInt(vr.v1, layout.regTypes[1], false)
      p.f.emitStore(v1, dstAddr, 8'i32)
  of vrMem:
    let sz = if layout.size > 0: layout.size else: vr.size
    if sz > 0:
      p.f.emitMemCpy(dstAddr, vr.val, uint32(sz))

proc toAddr(p: ProcCtx; vr: ValRep; layout: TypeLayout): ClifVal =
  if vr.kind == vrMem:
    return vr.val
  let sz = max(1, layout.size)
  let al = max(1, layout.align)
  let slot = p.f.newSlot(sz, al)
  let address = p.f.emitStackAddr(slot, 0'i32)
  p.storeVal(address, vr, layout)
  result = address

proc zeroVal(p: ProcCtx; t: PType): ValRep =
  let l = classifyType(p.g.config, t)
  case l.kind
  of akVoid:
    voidRep()
  of akScalar:
    let z = if l.scalarTy == itF32: p.f.emitF32Const(0.0'f32)
            elif l.scalarTy == itF64: p.f.emitF64Const(0.0'f64)
            else: p.f.emitIConst(l.scalarTy, 0)
    scalarRep(z, t, l)
  of akRegPair:
    let z0 = if l.regTypes[0] == itF32: p.f.emitF32Const(0.0'f32)
             elif l.regTypes[0] == itF64: p.f.emitF64Const(0.0'f64)
             else: p.f.emitIConst(l.regTypes[0], 0)
    if l.regTypes.len >= 2:
      let z1 = if l.regTypes[1] == itF32: p.f.emitF32Const(0.0'f32)
               elif l.regTypes[1] == itF64: p.f.emitF64Const(0.0'f64)
               else: p.f.emitIConst(l.regTypes[1], 0)
      pairRep(z0, z1, true, t, l)
    else:
      pairRep(z0, InvalidVal, false, t, l)
  of akMemory:
    let slot = p.f.newSlot(max(1, l.size), max(1, l.align))
    let address = p.f.emitStackAddr(slot, 0'i32)
    let zb = p.f.emitIConst(itI8, 0)
    p.f.emitMemSet(address, zb, uint32(max(1, l.size)))
    if l.hasMType:
      let rtti = genTypeInfoV2Data(p.g, t, unknownLineInfo, p.idgen)
      if rtti != InvalidData:
        let rttiAddr = p.f.emitDataAddr(rtti)
        p.f.emitStore(rttiAddr, address, 0'i32)
    memRep(address, l.size, t, l)

# --- Exception (--exceptions:goto) helpers ---

proc emitErrorFlagPtr(p: ProcCtx): ClifVal =
  let (_, fid) = getCompilerProcFunc(p.g, "nimErrorFlag", p.idgen)
  if fid == InvalidFunc:
    return InvalidVal
  let rets = p.f.emitCall(fid, [], [itI64])
  result = rets[0]

proc emitLeaveReturn(p: ProcCtx) =
  ## Emits a return of the current function's `result` (or default zero).
  if p.f.isTerminated: return
  if p.hasSret:
    p.f.emitReturn([])
  elif p.retLayout.kind == akVoid:
    p.f.emitReturn([])
  elif p.resultSym != nil and p.resultSym.id in p.locals:
    let loc = p.locals[p.resultSym.id]
    case loc.kind
    of lkVar:
      let v = p.f.emitVarGet(loc.varId)
      p.f.emitReturn([p.coerceInt(v, p.retLayout.scalarTy, p.retLayout.isSigned)])
    of lkSlot:
      let address = p.f.emitStackAddr(loc.slotId, 0'i32)
      let vr = memRep(address, loc.layout.size, loc.typ, loc.layout)
      if p.retLayout.kind == akScalar:
        p.f.emitReturn([p.toScalar(vr, p.retLayout.scalarTy, p.retLayout.isSigned)])
      else:
        let (v0, v1, hasV1) = p.toPair(vr, p.retLayout)
        if hasV1: p.f.emitReturn([v0, v1])
        else: p.f.emitReturn([v0])
    of lkPtr:
      let address = p.f.emitVarGet(loc.varId)
      let vr = memRep(address, loc.layout.size, loc.typ, loc.layout)
      if p.retLayout.kind == akScalar:
        p.f.emitReturn([p.toScalar(vr, p.retLayout.scalarTy, p.retLayout.isSigned)])
      else:
        let (v0, v1, hasV1) = p.toPair(vr, p.retLayout)
        if hasV1: p.f.emitReturn([v0, v1])
        else: p.f.emitReturn([v0])
    of lkOpenArray:
      let v0 = p.f.emitVarGet(loc.varId)
      let v1 = p.f.emitVarGet(loc.lenVarId)
      p.f.emitReturn([v0, v1])
  else:
    let z = p.zeroVal(if p.owner != nil and p.owner.typ != nil and p.owner.typ.kind == tyProc: p.owner.typ.returnType else: nil)
    if p.retLayout.kind == akScalar:
      p.f.emitReturn([p.toScalar(z, p.retLayout.scalarTy, p.retLayout.isSigned)])
    elif p.retLayout.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(z, p.retLayout)
      if hasV1: p.f.emitReturn([v0, v1])
      else: p.f.emitReturn([v0])
    else:
      p.f.emitReturn([])

proc emitUnwindJump(p: ProcCtx) =
  ## Jump to the nearest enclosing `try` error handler, or run active finallies and return.
  if p.f.isTerminated: return
  if p.excHandlers.len > 0:
    p.f.emitJump(p.excHandlers[^1].errBlk)
  else:
    # Run active finallies outside try (if any) and return
    let saved = p.finallyStack
    for i in countdown(saved.len - 1, 0):
      p.finallyStack.setLen(i)
      p.genStmt(saved[i])
    p.finallyStack = saved
    p.emitLeaveReturn()

proc emitErrorCheck(p: ProcCtx) =
  ## After a potentially-raising call under `--exceptions:goto`, check `nimErrorFlag()[]`.
  if p.g.config.exc != excGoto or p.inSystemNoExc or p.f.isTerminated:
    return
  let flagPtr = p.emitErrorFlagPtr()
  if flagPtr == InvalidVal: return
  let flagVal = p.f.emitLoad(itI8, flagPtr, 0'i32)
  let zero = p.f.emitIConst(itI8, 0)
  let isErr = p.f.emitICmp(iccNe, flagVal, zero)
  let errBlk = p.f.newBlock()
  let contBlk = p.f.newBlock()
  p.f.emitBrIf(isErr, errBlk, contBlk)
  p.f.switchToBlock(errBlk)
  p.emitUnwindJump()
  p.f.switchToBlock(contBlk)

proc callCanRaise(p: ProcCtx; callee: PNode): bool =
  if p.g.config.exc != excGoto or p.inSystemNoExc: return false
  if callee.kind == nkSym:
    let s = callee.sym
    if {sfNeverRaises, sfImportc} * s.flags != {}:
      return false
    if sfCompilerProc in s.flags:
      if s.name.s in ["raiseExceptionEx", "reraiseException", "raiseOverflow",
                      "raiseDivByZero", "raiseIndexError2", "raiseIndexError3",
                      "raiseRangeErrorI", "raiseRangeErrorU", "raiseRangeErrorF",
                      "raiseRangeErrorNoArgs", "raiseFieldError2", "raiseFieldErrorStr",
                      "raiseObjectConversionError", "raiseObjectAssignmentError",
                      "raiseFloatInvalidOp", "raiseFloatOverflow", "failedAssertImpl",
                      "sysFatal"]:
        return true
      return false
    if optPanics in p.g.config.globalOptions:
      return canRaise(callee)
    return canRaiseConservative(callee)
  result = true

# --- RTTI (TNimTypeV2) generation ---

proc getObjDepth(t: PType): int16 =
  var x = t
  result = -1'i16
  while x != nil:
    x = skipTypes(x, skipPtrs)
    x = x.baseClass
    inc result

proc genDisplayElem(d: MD5Digest): uint32 =
  result = 0'u32
  for i in 0..3:
    result += uint32(d[i])
    result = result shl 8

proc safeGetBody(g: ModuleGraph; s: PSym): PNode =
  if s == nil or s.ast == nil or s.ast.len <= bodyPos:
    return nil
  result = getBody(g, s)

proc genRttiWrapper(g: ClifGen; t: PType; op: TTypeAttachedOp;
                    info: TLineInfo; idgen: IdGenerator): FuncId =
  let theProc = getAttachedOp(g.graph, t, op)
  if theProc == nil: return InvalidFunc
  let body = safeGetBody(g.graph, theProc)
  if body == nil or body.len == 0: return InvalidFunc

  let key = $ord(op) & "_" & $hashType(t, g.config)
  if key in g.rttiHookCache:
    return g.rttiHookCache[key]

  let targetFid = declareOrQueueProc(g, theProc, idgen)
  let targetDecl = g.ir.funcs[targetFid.int]
  let targetSig = g.ir.sigs[targetDecl.sigId.int]

  let isTrace = op == attachedTrace
  let sigId =
    if isTrace: g.ir.internSig([itI64, itI64], [], ccSystemV, 0'u8)
    else: g.ir.internSig([itI64], [], ccSystemV, 0'u8)
  inc g.constCounter
  let wName = (if isTrace: "__nim_rtti_trace_" else: "__nim_rtti_destr_") & $g.constCounter
  let fid = g.ir.declareFunc(wName, sigId, lkLocal)
  g.rttiHookCache[key] = fid

  let f = g.ir.defineFunc(fid)
  let p0 = f.emitParam(0)
  var callArgs = @[p0]
  if isTrace:
    let p1 = f.emitParam(1)
    callArgs.add p1
  # If target takes value by regpair/scalar instead of pointer, adapt;
  # standard `=destroy(x: var T)` and `=trace(x: var T, env: pointer)` take pointer!
  if targetSig.params.len == callArgs.len:
    discard f.emitCall(targetFid, callArgs, targetSig.rets)
  f.emitReturn([])
  result = fid

proc genTypeInfoV2Data(g: ClifGen; t: PType; info: TLineInfo; idgen: IdGenerator): DataId =
  if t == nil: return InvalidData
  let cleanT = t.skipTypes(abstractInst + {tyRange, tyOwned, tySink} - {tyDistinct})
  let hashStr = $hashType(cleanT, g.config)
  if hashStr in g.rttiCache:
    return g.rttiCache[hashStr]

  let tiSym = getCompilerProc(g.graph, "TNimTypeV2")
  if tiSym == nil or tiSym.typ == nil:
    return InvalidData

  let tiTyp = tiSym.typ.skipTypes(abstractInst)
  computeSizeAlign(g.config, tiTyp)
  let baseSize = max(56, tiTyp.size.int)
  let dispatchMethods = toSeq(getMethodsPerType(g.graph, cleanT))
  let totalSize = baseSize + dispatchMethods.len * 8

  inc g.constCounter
  let tiName = "NTIv2_" & hashStr & "_" & $g.constCounter
  # Reserve slot early to break cyclic RTTI references
  let stubId = g.ir.declareData(tiName, lkLocal, 0'u8, 8'u32, uint32(totalSize),
                                newSeq[byte](totalSize))
  g.rttiCache[hashStr] = stubId

  var bytes = newSeq[byte](totalSize)
  var relocs: seq[ClifReloc] = @[]

  let objL = classifyType(g.config, cleanT)
  let objDepth = if cleanT.kind == tyObject: getObjDepth(cleanT) else: -1'i16
  var flags = 0'i64
  if not canFormAcycle(g.graph, cleanT):
    flags = flags or 1'i64

  # Destructor hook
  let destrOff = getFieldOffsetByName(g.config, tiTyp, "destructor")
  if destrOff >= 0:
    let destrFid = genRttiWrapper(g, cleanT, attachedDestructor, info, idgen)
    if destrFid != InvalidFunc:
      relocs.add ClifReloc(offset: uint32(destrOff), kind: rkFuncAddr,
                           targetId: destrFid.uint32, addend: 0'i64)

  # Size, align, depth
  let sizeOff = getFieldOffsetByName(g.config, tiTyp, "size")
  if sizeOff >= 0:
    bytes.putLeI64(sizeOff, int64(max(1, objL.size)))
  let alignOff = getFieldOffsetByName(g.config, tiTyp, "align")
  if alignOff >= 0:
    bytes.putLeU16(alignOff, uint16(max(1, objL.align)))
  let depthOff = getFieldOffsetByName(g.config, tiTyp, "depth")
  if depthOff >= 0:
    bytes.putLeU16(depthOff, cast[uint16](objDepth))

  # Display array (for `isObjDisplayCheck`)
  let dispOff = getFieldOffsetByName(g.config, tiTyp, "display")
  if dispOff >= 0 and objDepth >= 0:
    var tokens = newSeq[uint32](objDepth.int + 1)
    var cur = cleanT
    var i = 0
    while cur != nil and i <= objDepth.int:
      cur = skipTypes(cur, skipPtrs)
      tokens[i] = genDisplayElem(MD5Digest(hashType(cur, g.config)))
      cur = cur.baseClass
      inc i
    var dispBytes = newSeq[byte]((objDepth.int + 1) * 4)
    for k in 0 .. objDepth.int:
      let tok = tokens[objDepth.int - k]
      dispBytes.putLeU32(k * 4, tok)
    inc g.constCounter
    let dispData = g.ir.declareData("__nim_disp_" & $g.constCounter, lkLocal, 0'u8,
                                    4'u32, uint32(dispBytes.len), dispBytes)
    relocs.add ClifReloc(offset: uint32(dispOff), kind: rkDataAddr,
                         targetId: dispData.uint32, addend: 0'i64)

  # Optional type name (when `-d:nimTypeNames`)
  let nameOff = getFieldOffsetByName(g.config, tiTyp, "name")
  if nameOff >= 0:
    let tname = if cleanT.sym != nil: cleanT.sym.name.s else: hashStr
    let cstrId = g.getCStringData(tname)
    relocs.add ClifReloc(offset: uint32(nameOff), kind: rkDataAddr,
                         targetId: cstrId.uint32, addend: 0'i64)

  # Trace hook
  let traceOff = getFieldOffsetByName(g.config, tiTyp, "traceImpl")
  if traceOff >= 0:
    let traceFid = genRttiWrapper(g, cleanT, attachedTrace, info, idgen)
    if traceFid != InvalidFunc:
      relocs.add ClifReloc(offset: uint32(traceOff), kind: rkFuncAddr,
                           targetId: traceFid.uint32, addend: 0'i64)

  # Flags
  let flagsOff = getFieldOffsetByName(g.config, tiTyp, "flags")
  if flagsOff >= 0:
    bytes.putLeI64(flagsOff, flags)

  # Method vTable entries
  let vtableOff = getFieldOffsetByName(g.config, tiTyp, "vTable")
  if vtableOff >= 0 and dispatchMethods.len > 0:
    for i, meth in dispatchMethods:
      let mfid = declareOrQueueProc(g, meth, idgen)
      relocs.add ClifReloc(offset: uint32(vtableOff + i * 8), kind: rkFuncAddr,
                           targetId: mfid.uint32, addend: 0'i64)

  g.ir.datas[stubId.int].initBytes = bytes
  g.ir.datas[stubId.int].relocs = relocs
  result = stubId

# --- Global variables & constants ---

proc ensureGlobal(g: ClifGen; s: PSym; idgen: IdGenerator): DataId =
  if s.id in g.globals:
    return g.globals[s.id]
  let l = classifyType(g.config, s.typ)
  let name = mangleSym(g.config, s)
  # Nim's C backend defines `cmdCount`, `cmdLine`, and `nim_program_result` in generated `main()`,
  # while `std/cmdline` and `system` reference them via `{.importc.}`. Define & deduplicate them here.
  if name == "cmdCount" or s.name.s == "cmdCount":
    if g.cmdCountData == InvalidData:
      g.cmdCountData = g.ir.declareData("cmdCount", lkExport, dfWritable or dfZeroInit,
                                        uint32(max(4, l.align)), uint32(max(4, l.size)))
    g.globals[s.id] = g.cmdCountData
    return g.cmdCountData
  elif name == "cmdLine" or s.name.s == "cmdLine":
    if g.cmdLineData == InvalidData:
      g.cmdLineData = g.ir.declareData("cmdLine", lkExport, dfWritable or dfZeroInit,
                                       uint32(max(8, l.align)), uint32(max(8, l.size)))
    g.globals[s.id] = g.cmdLineData
    return g.cmdLineData
  elif name == "nim_program_result" or (sfSystemModule in s.getModule.flags and s.name.s == "programResult"):
    if g.programResultData == InvalidData:
      g.programResultData = g.ir.declareData("nim_program_result", lkExport, dfWritable or dfZeroInit,
                                             uint32(max(8, l.align)), uint32(max(8, l.size)))
    g.globals[s.id] = g.programResultData
    return g.programResultData
  if sfImportc in s.flags:
    result = g.ir.declareData(name, lkImport, dfWritable, uint32(max(1, l.align)), 0'u32)
    g.globals[s.id] = result
    return
  let linkage = if sfExportc in s.flags: lkExport else: lkLocal
  var flags = dfWritable or dfZeroInit
  if sfThread in s.flags and optThreads in g.config.globalOptions:
    flags = flags or dfTls
  let sz = uint32(max(1, l.size))
  let al = uint32(max(1, l.align))
  result = g.ir.declareData(name, linkage, flags, al, sz)
  g.globals[s.id] = result

# --- Demand-driven proc declaration & worklist ---

proc declareOrQueueProc(g: ClifGen; s: PSym; idgen: IdGenerator): FuncId =
  if s == nil: return InvalidFunc
  if s.id in g.procDecls:
    return g.procDecls[s.id]

  let isClosureDef = s.typ != nil and s.typ.kind == tyProc and s.typ.callConv == ccClosure
  let built = buildProcSig(g.config, g.ir, s.typ, isClosureDef)
  let name = mangleSym(g.config, s)

  if sfImportc in s.flags:
    result = g.ir.declareFunc(name, built.sigId, lkImport)
    g.procDecls[s.id] = result
    g.procSigs[s.id] = built.sigId
    return

  let linkage =
    if sfExportc in s.flags or sfCompilerProc in s.flags or name == "main":
      lkExport
    else:
      lkLocal
  result = g.ir.declareFunc(name, built.sigId, linkage)
  g.procDecls[s.id] = result
  g.procSigs[s.id] = built.sigId

  if not g.emittedProcs.containsOrIncl(s.id):
    let modSym = s.getModule
    let useIdgen =
      if modSym != nil and modSym.id in g.modMap and g.modMap[modSym.id].idgen != nil:
        g.modMap[modSym.id].idgen
      elif idgen != nil:
        idgen
      elif modSym != nil:
        idGeneratorFromModule(modSym)
      else:
        g.mainIdgen
    g.worklist.add (s, useIdgen)

proc getCompilerProcFunc(g: ClifGen; name: string; idgen: IdGenerator): tuple[sym: PSym, fid: FuncId] =
  let sym = getCompilerProc(g.graph, name)
  if sym == nil:
    return (nil, InvalidFunc)
  result = (sym, declareOrQueueProc(g, sym, idgen))

# --- Pre-scan for address-taken local variables ---

proc scanAddrTaken(n: PNode; addrTaken: var IntSet) =
  if n == nil: return
  case n.kind
  of nkAddr, nkHiddenAddr:
    if n.len > 0:
      var cur = n[0]
      while cur.kind in {nkDotExpr, nkCheckedFieldExpr, nkBracketExpr, nkObjUpConv, nkObjDownConv}:
        cur = cur[0]
      if cur.kind == nkSym:
        addrTaken.incl cur.sym.id
    for c in n: scanAddrTaken(c, addrTaken)
  of nkCallKinds:
    # Check if any argument is passed to a `var`/`lent` param
    if n.len > 0 and n[0].typ != nil:
      let pt = n[0].typ.skipTypes(abstractInst)
      if pt.kind == tyProc and pt.n != nil:
        for i in 1 ..< min(n.len, pt.n.len):
          if pt.n[i].kind == nkSym and pt.n[i].sym.typ.kind in {tyVar, tyLent}:
            var cur = n[i]
            while cur.kind in {nkHiddenAddr, nkAddr, nkDotExpr, nkCheckedFieldExpr, nkBracketExpr}:
              cur = cur[0]
            if cur.kind == nkSym:
              addrTaken.incl cur.sym.id
    for c in n: scanAddrTaken(c, addrTaken)
  of nkNone..nkNilLit, nkTypeSection, nkProcDef, nkFuncDef, nkMethodDef,
     nkConverterDef, nkIteratorDef, nkMacroDef, nkTemplateDef:
    discard
  else:
    for c in n: scanAddrTaken(c, addrTaken)

# --- Local allocation & initialization ---

proc allocLocal(p: ProcCtx; s: PSym; zeroInit: bool = true): LocalInfo =
  if s.id in p.locals:
    return p.locals[s.id]
  let l = classifyType(p.g.config, s.typ)
  let mustSlot = (l.kind in {akMemory, akRegPair}) or (s.id in p.addrTaken) or
                 (s.kind == skResult and p.hasSret)
  if s.kind == skResult and p.hasSret:
    let v = p.f.newVar(itI64)
    p.f.emitVarSet(v, p.sretVal)
    result = LocalInfo(kind: lkPtr, varId: v, typ: s.typ, layout: l)
    if zeroInit and sfNoInit notin s.flags:
      let zb = p.f.emitIConst(itI8, 0)
      p.f.emitMemSet(p.sretVal, zb, uint32(max(1, l.size)))
      if l.hasMType:
        let rtti = genTypeInfoV2Data(p.g, s.typ, s.info, p.idgen)
        if rtti != InvalidData:
          p.f.emitStore(p.f.emitDataAddr(rtti), p.sretVal, 0'i32)
  elif l.kind == akVoid:
    let v = p.f.newVar(itI64)
    p.f.emitVarSet(v, p.f.emitIConst(itI64, 0))
    result = LocalInfo(kind: lkVar, varId: v, typ: s.typ, layout: l)
  elif mustSlot:
    let slot = p.f.newSlot(max(1, l.size), max(1, l.align))
    result = LocalInfo(kind: lkSlot, slotId: slot, typ: s.typ, layout: l)
    if zeroInit and sfNoInit notin s.flags:
      let address = p.f.emitStackAddr(slot, 0'i32)
      let zb = p.f.emitIConst(itI8, 0)
      p.f.emitMemSet(address, zb, uint32(max(1, l.size)))
      if l.hasMType:
        let rtti = genTypeInfoV2Data(p.g, s.typ, s.info, p.idgen)
        if rtti != InvalidData:
          p.f.emitStore(p.f.emitDataAddr(rtti), address, 0'i32)
  else:
    let v = p.f.newVar(l.scalarTy)
    if zeroInit:
      let z = if l.scalarTy == itF32: p.f.emitF32Const(0.0'f32)
              elif l.scalarTy == itF64: p.f.emitF64Const(0.0'f64)
              else: p.f.emitIConst(l.scalarTy, 0)
      p.f.emitVarSet(v, z)
    result = LocalInfo(kind: lkVar, varId: v, typ: s.typ, layout: l)
  p.locals[s.id] = result

# --- OpenArray extraction ---

proc genOpenArrayPair(p: ProcCtx; n: PNode): tuple[dataPtr, lenVal: ClifVal] =
  ## Evaluates `n` as an `(dataPtr: i64, len: i64)` pair for openArray/varargs.
  if n.kind == nkHiddenStdConv and n.len == 2:
    return p.genOpenArrayPair(n[1])
  if n.kind == nkHiddenAddr and n.len == 1:
    return p.genOpenArrayPair(n[0])
  if n.kind == nkHiddenDeref and n.len == 1 and n[0].typ != nil:
    let b0 = n[0].typ.skipTypes(abstractInst)
    if b0.kind in {tyVar, tyLent} and b0.elementType.skipTypes(abstractInst).kind in {tyOpenArray, tyVarargs}:
      return p.genOpenArrayPair(n[0])
  # `toOpenArray(x, lo, hi)` lowered as `mSlice`
  if n.kind in nkCallKinds and n.len >= 4 and n[0].kind == nkSym and n[0].sym.magic == mSlice:
    let baseNode = n[1]
    let lo = p.toScalar(p.genExpr(n[2]), itI64, true)
    let hi = p.toScalar(p.genExpr(n[3]), itI64, true)
    let diff = p.f.emitBinOp(opISub, hi, lo)
    let one = p.f.emitIConst(itI64, 1)
    let slLen = p.f.emitBinOp(opIAdd, diff, one)
    let bt = baseNode.typ.skipTypes(abstractVar + {tyRange, tyOwned, tySink})
    var elemSize = 1
    var basePtr: ClifVal
    case bt.kind
    of tyString:
      elemSize = 1
      let payPtr =
        if baseNode.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}:
          p.f.emitLoad(itI64, p.genAddr(baseNode), 8'i32)
        else:
          p.toPair(p.genExpr(baseNode), classifyType(p.g.config, bt)).v1
      let zero = p.f.emitIConst(itI64, 0)
      let isNilP = p.f.emitICmp(iccEq, payPtr, zero)
      let dataOff = p.f.emitIConst(itI64, 8)
      let dataStart = p.f.emitBinOp(opIAdd, payPtr, dataOff)
      basePtr = p.f.emitSelect(isNilP, zero, dataStart)
    of tySequence:
      let el = classifyType(p.g.config, bt.elementType)
      elemSize = max(1, el.size)
      let payPtr =
        if baseNode.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}:
          p.f.emitLoad(itI64, p.genAddr(baseNode), 8'i32)
        else:
          p.toPair(p.genExpr(baseNode), classifyType(p.g.config, bt)).v1
      let zero = p.f.emitIConst(itI64, 0)
      let isNilP = p.f.emitICmp(iccEq, payPtr, zero)
      let dataOff = p.f.emitIConst(itI64, int64(seqDataOffset(p.g.config, bt.elementType)))
      let dataStart = p.f.emitBinOp(opIAdd, payPtr, dataOff)
      basePtr = p.f.emitSelect(isNilP, zero, dataStart)
    of tyArray:
      let el = classifyType(p.g.config, bt.elementType)
      elemSize = max(1, el.size)
      basePtr = p.genAddr(baseNode)
    of tyOpenArray, tyVarargs:
      let el = classifyType(p.g.config, bt.elementType)
      elemSize = max(1, el.size)
      let (bp, _) = p.genOpenArrayPair(baseNode)
      basePtr = bp
    of tyPtr, tyUncheckedArray, tyCstring:
      let el = if bt.kind == tyCstring: TypeLayout(size: 1)
               else: classifyType(p.g.config, bt.elementType)
      elemSize = max(1, el.size)
      basePtr = p.toScalar(p.genExpr(baseNode), itI64, false)
    else:
      basePtr = p.genAddr(baseNode)
    let byteOff = p.f.emitBinOp(opIMul, lo, p.f.emitIConst(itI64, int64(elemSize)))
    return (p.f.emitBinOp(opIAdd, basePtr, byteOff), slLen)

  let t = n.typ.skipTypes(abstractVar + {tyRange, tyOwned, tySink})
  case t.kind
  of tyOpenArray, tyVarargs:
    if n.kind == nkSym and n.sym.id in p.locals and p.locals[n.sym.id].kind == lkOpenArray:
      let loc = p.locals[n.sym.id]
      return (p.f.emitVarGet(loc.varId), p.f.emitVarGet(loc.lenVarId))
    let vr = p.genExpr(n)
    let (v0, v1, _) = p.toPair(vr, classifyType(p.g.config, t))
    return (v0, v1)
  of tyArray:
    let cnt = toInt64(lengthOrd(p.g.config, t.indexType))
    let address =
      if n.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}: p.genAddr(n)
      else: p.toAddr(p.genExpr(n), classifyType(p.g.config, t))
    return (address, p.f.emitIConst(itI64, cnt))
  of tyString:
    var slen, payPtr: ClifVal
    if n.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}:
      let a = p.genAddr(n)
      slen = p.f.emitLoad(itI64, a, 0'i32)
      payPtr = p.f.emitLoad(itI64, a, 8'i32)
    else:
      let vr = p.genExpr(n)
      (slen, payPtr, _) = p.toPair(vr, classifyType(p.g.config, t))
    let zero = p.f.emitIConst(itI64, 0)
    let isNilP = p.f.emitICmp(iccEq, payPtr, zero)
    let dataStart = p.f.emitBinOp(opIAdd, payPtr, p.f.emitIConst(itI64, 8))
    let dptr = p.f.emitSelect(isNilP, zero, dataStart)
    return (dptr, slen)
  of tySequence:
    var slen, payPtr: ClifVal
    if n.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}:
      let a = p.genAddr(n)
      slen = p.f.emitLoad(itI64, a, 0'i32)
      payPtr = p.f.emitLoad(itI64, a, 8'i32)
    else:
      let vr = p.genExpr(n)
      (slen, payPtr, _) = p.toPair(vr, classifyType(p.g.config, t))
    let zero = p.f.emitIConst(itI64, 0)
    let isNilP = p.f.emitICmp(iccEq, payPtr, zero)
    let dataStart = p.f.emitBinOp(opIAdd, payPtr,
                                  p.f.emitIConst(itI64, int64(seqDataOffset(p.g.config, t.elementType))))
    let dptr = p.f.emitSelect(isNilP, zero, dataStart)
    return (dptr, slen)
  of tyCstring:
    let cs = p.toScalar(p.genExpr(n), itI64, false)
    let (_, lenFid) = getCompilerProcFunc(p.g, "nimCStrLen", p.idgen)
    let lenVal =
      if lenFid != InvalidFunc: p.f.emitCall(lenFid, [cs], [itI64])[0]
      else: p.f.emitCall(p.g.getLibcFunc("strlen", [itI64], [itI64]), [cs], [itI64])[0]
    return (cs, lenVal)
  else:
    if n.kind == nkBracket:
      let elemT = if n.len > 0: n[0].typ else: getSysType(p.g.graph, n.info, tyInt)
      let el = classifyType(p.g.config, elemT)
      let elemSz = max(1, el.size)
      let totalSz = max(1, n.len * elemSz)
      let slot = p.f.newSlot(totalSz, max(1, el.align))
      let baseAddr = p.f.emitStackAddr(slot, 0'i32)
      for i in 0 ..< n.len:
        let ev = p.genExpr(n[i])
        let dst = if i == 0: baseAddr
                  else: p.f.emitBinOp(opIAdd, baseAddr, p.f.emitIConst(itI64, int64(i * elemSz)))
        p.storeVal(dst, ev, el)
      return (baseAddr, p.f.emitIConst(itI64, int64(n.len)))
    let vr = p.genExpr(n)
    return (p.toAddr(vr, classifyType(p.g.config, t)), p.f.emitIConst(itI64, 0))

# --- Address computation (Lvalues) ---

proc genAddr(p: ProcCtx; n: PNode): ClifVal =
  case n.kind
  of nkSym:
    let s = n.sym
    if s.id in p.locals:
      let loc = p.locals[s.id]
      case loc.kind
      of lkSlot:
        return p.f.emitStackAddr(loc.slotId, 0'i32)
      of lkPtr:
        return p.f.emitVarGet(loc.varId)
      of lkVar:
        # Spill into a temporary slot if address was unexpectedly requested
        let slot = p.f.newSlot(max(1, loc.layout.size), max(1, loc.layout.align))
        let address = p.f.emitStackAddr(slot, 0'i32)
        p.f.emitStore(p.f.emitVarGet(loc.varId), address, 0'i32)
        return address
      of lkOpenArray:
        return p.f.emitVarGet(loc.varId)
    elif s.kind in {skVar, skLet, skForVar, skTemp, skResult}:
      if sfImportc in s.flags and needsCShimVar(p.g.config, s):
        let fid = p.g.getShimVarAddr(s)
        return p.f.emitCall(fid, [], [itI64])[0]
      let did = p.g.ensureGlobal(s, p.idgen)
      return p.f.emitDataAddr(did)
    elif s.kind == skConst:
      let vr = p.genExpr(n)
      return p.toAddr(vr, classifyType(p.g.config, s.typ))
    elif s.kind in routineKinds:
      let fid = declareOrQueueProc(p.g, s, p.idgen)
      return p.f.emitFuncAddr(fid)
    else:
      return p.f.emitIConst(itI64, 0)
  of nkDerefExpr, nkHiddenDeref:
    let baseT = n[0].typ.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
    if baseT.kind in {tyVar, tyLent}:
      if n[0].kind == nkSym and n[0].sym.id in p.locals and p.locals[n[0].sym.id].kind == lkPtr:
        return p.f.emitVarGet(p.locals[n[0].sym.id].varId)
      return p.toScalar(p.genExpr(n[0]), itI64, false)
    if baseT.kind in {tyPtr, tyRef, tyPointer, tyCstring}:
      return p.toScalar(p.genExpr(n[0]), itI64, false)
    return p.genAddr(n[0])
  of nkAddr, nkHiddenAddr:
    return p.genAddr(n[0])
  of nkDotExpr:
    let baseNode = n[0]
    let baseT = baseNode.typ.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
    var baseAddr: ClifVal
    if baseT.kind in {tyVar, tyLent}:
      if baseNode.kind == nkSym and baseNode.sym.id in p.locals and p.locals[baseNode.sym.id].kind == lkPtr:
        baseAddr = p.f.emitVarGet(p.locals[baseNode.sym.id].varId)
      else:
        baseAddr = p.toScalar(p.genExpr(baseNode), itI64, false)
    elif baseT.kind in {tyPtr, tyRef}:
      baseAddr = p.toScalar(p.genExpr(baseNode), itI64, false)
    else:
      baseAddr = p.genAddr(baseNode)
    let objT = baseT.skipTypes(abstractPtrs + abstractInst + {tyRange, tyOwned, tySink})
    let off =
      if n[1].kind == nkSym:
        if objT.kind == tyTuple:
          getTupleFieldOffset(p.g.config, objT, n[1].sym.position)
        else:
          getFieldOffset(p.g.config, objT, n[1].sym)
      else:
        0
    if off == 0:
      return baseAddr
    return p.f.emitBinOp(opIAdd, baseAddr, p.f.emitIConst(itI64, int64(off)))
  of nkCheckedFieldExpr:
    return p.genAddr(n[0])
  of nkBracketExpr:
    let arrNode = n[0]
    let idxVal = p.toScalar(p.genExpr(n[1]), itI64, true)
    let arrT = arrNode.typ.skipTypes(abstractVar + {tyRange, tyOwned, tySink})
    case arrT.kind
    of tyArray:
      let firstIdx = toInt64(firstOrd(p.g.config, arrT.indexType))
      let adjIdx =
        if firstIdx != 0: p.f.emitBinOp(opISub, idxVal, p.f.emitIConst(itI64, firstIdx))
        else: idxVal
      let el = classifyType(p.g.config, arrT.elementType)
      let baseAddr = p.genAddr(arrNode)
      let byteOff = p.f.emitBinOp(opIMul, adjIdx, p.f.emitIConst(itI64, int64(max(1, el.size))))
      return p.f.emitBinOp(opIAdd, baseAddr, byteOff)
    of tyString:
      let vr = p.genExpr(arrNode)
      let (_, payPtr, _) = p.toPair(vr, classifyType(p.g.config, arrT))
      let dataStart = p.f.emitBinOp(opIAdd, payPtr, p.f.emitIConst(itI64, 8))
      return p.f.emitBinOp(opIAdd, dataStart, idxVal)
    of tySequence:
      let vr = p.genExpr(arrNode)
      let (_, payPtr, _) = p.toPair(vr, classifyType(p.g.config, arrT))
      let hdrOff = seqDataOffset(p.g.config, arrT.elementType)
      let dataStart = p.f.emitBinOp(opIAdd, payPtr, p.f.emitIConst(itI64, int64(hdrOff)))
      let el = classifyType(p.g.config, arrT.elementType)
      let byteOff = p.f.emitBinOp(opIMul, idxVal, p.f.emitIConst(itI64, int64(max(1, el.size))))
      return p.f.emitBinOp(opIAdd, dataStart, byteOff)
    of tyOpenArray, tyVarargs:
      let (basePtr, _) = p.genOpenArrayPair(arrNode)
      let el = classifyType(p.g.config, arrT.elementType)
      let byteOff = p.f.emitBinOp(opIMul, idxVal, p.f.emitIConst(itI64, int64(max(1, el.size))))
      return p.f.emitBinOp(opIAdd, basePtr, byteOff)
    of tyCstring:
      let basePtr = p.toScalar(p.genExpr(arrNode), itI64, false)
      return p.f.emitBinOp(opIAdd, basePtr, idxVal)
    of tyUncheckedArray:
      let basePtr = p.genAddr(arrNode)
      let el = classifyType(p.g.config, arrT.elementType)
      let byteOff = p.f.emitBinOp(opIMul, idxVal, p.f.emitIConst(itI64, int64(max(1, el.size))))
      return p.f.emitBinOp(opIAdd, basePtr, byteOff)
    of tyPtr, tyRef:
      let basePtr = p.toScalar(p.genExpr(arrNode), itI64, false)
      let inner = arrT.elementType.skipTypes(abstractInst)
      let elemT =
        if inner.kind in {tyArray, tyUncheckedArray}: inner.elementType
        else: inner
      let el = classifyType(p.g.config, elemT)
      let byteOff = p.f.emitBinOp(opIMul, idxVal, p.f.emitIConst(itI64, int64(max(1, el.size))))
      return p.f.emitBinOp(opIAdd, basePtr, byteOff)
    of tyTuple:
      let idx = if n[1].kind in {nkCharLit..nkUInt64Lit}: n[1].intVal.int else: 0
      let off = getTupleFieldOffset(p.g.config, arrT, idx)
      let baseAddr = p.genAddr(arrNode)
      if off == 0: return baseAddr
      return p.f.emitBinOp(opIAdd, baseAddr, p.f.emitIConst(itI64, int64(off)))
    else:
      return p.genAddr(arrNode)
  of nkObjUpConv, nkObjDownConv:
    return p.genAddr(n[0])
  of nkHiddenStdConv, nkHiddenSubConv, nkConv, nkCast:
    if n.len == 2:
      return p.genAddr(n[1])
    return p.f.emitIConst(itI64, 0)
  of nkStmtListExpr:
    for i in 0 ..< n.len - 1:
      p.genStmt(n[i])
    return p.genAddr(n[^1])
  else:
    let vr = p.genExpr(n)
    return p.toAddr(vr, classifyType(p.g.config, n.typ))

# --- Assignment helper ---

proc assignToNode(p: ProcCtx; lhs: PNode; vr: ValRep) =
  let l = classifyType(p.g.config, lhs.typ)
  if l.kind == akVoid: return
  if lhs.kind == nkSym and lhs.sym.id in p.locals:
    let loc = p.locals[lhs.sym.id]
    case loc.kind
    of lkVar:
      let v = p.toScalar(vr, loc.layout.scalarTy, loc.layout.isSigned)
      p.f.emitVarSet(loc.varId, v)
      return
    of lkSlot:
      let address = p.f.emitStackAddr(loc.slotId, 0'i32)
      p.storeVal(address, vr, loc.layout)
      return
    of lkPtr:
      let address = p.f.emitVarGet(loc.varId)
      let symBase = loc.typ.skipTypes(abstractInst)
      let targetL =
        if symBase.kind in {tyVar, tyLent}:
          classifyType(p.g.config, symBase.elementType)
        else:
          loc.layout
      p.storeVal(address, vr, targetL)
      return
    of lkOpenArray:
      let (v0, v1, _) = p.toPair(vr, loc.layout)
      p.f.emitVarSet(loc.varId, v0)
      p.f.emitVarSet(loc.lenVarId, v1)
      return
  let dstAddr = p.genAddr(lhs)
  p.storeVal(dstAddr, vr, l)

# --- Overflow-checked integer arithmetic ---

proc emitCheckedIntBinOp(p: ProcCtx; op: uint8; a, b: ClifVal;
                         isSigned: bool; checkOvf: bool): ClifVal =
  let ty = p.f.valType(a)
  if not checkOvf or op notin {opIAdd, opISub, opIMul} or not isSigned:
    return p.f.emitBinOp(op, a, b)
  let ovfOp =
    case op
    of opIAdd: opSAddOvf
    of opISub: opSSubOvf
    else: opSMulOvf
  let (res, ovf) = p.f.emitOvfOp(ovfOp, a, b)
  let zero = p.f.emitIConst(itI8, 0)
  let isOvf = p.f.emitICmp(iccNe, ovf, zero)
  let trapBlk = p.f.newBlock()
  let okBlk = p.f.newBlock()
  p.f.emitBrIf(isOvf, trapBlk, okBlk)
  p.f.switchToBlock(trapBlk)
  let (_, raiseFid) = getCompilerProcFunc(p.g, "raiseOverflow", p.idgen)
  if raiseFid != InvalidFunc and not p.inSystemNoExc:
    discard p.f.emitCall(raiseFid, [], [])
    p.emitUnwindJump()
  else:
    p.f.emitTrap(tcOvf)
  p.f.switchToBlock(okBlk)
  result = res

proc emitCheckedDivRem(p: ProcCtx; isDiv, isSigned: bool; a, b: ClifVal): ClifVal =
  let ty = p.f.valType(a)
  let zero = p.f.emitIConst(ty, 0)
  let isZero = p.f.emitICmp(iccEq, b, zero)
  let div0Blk = p.f.newBlock()
  let okBlk = p.f.newBlock()
  p.f.emitBrIf(isZero, div0Blk, okBlk)
  p.f.switchToBlock(div0Blk)
  let (_, raiseFid) = getCompilerProcFunc(p.g, "raiseDivByZero", p.idgen)
  if raiseFid != InvalidFunc and not p.inSystemNoExc:
    discard p.f.emitCall(raiseFid, [], [])
    p.emitUnwindJump()
  else:
    p.f.emitTrap(tcDiv0)
  p.f.switchToBlock(okBlk)
  if isSigned and optOverflowCheck in p.options:
    # Check MIN_INT / -1 overflow
    let minVal = case ty
      of itI8: -128'i64
      of itI16: -32768'i64
      of itI32: -2147483648'i64
      else: low(int64)
    let isMin = p.f.emitICmp(iccEq, a, p.f.emitIConst(ty, minVal))
    let isNeg1 = p.f.emitICmp(iccEq, b, p.f.emitIConst(ty, -1))
    let isOvf = p.f.emitBinOp(opBAnd, isMin, isNeg1)
    let ovfBlk = p.f.newBlock()
    let ok2Blk = p.f.newBlock()
    p.f.emitBrIf(isOvf, ovfBlk, ok2Blk)
    p.f.switchToBlock(ovfBlk)
    let (_, ovfFid) = getCompilerProcFunc(p.g, "raiseOverflow", p.idgen)
    if ovfFid != InvalidFunc and not p.inSystemNoExc:
      discard p.f.emitCall(ovfFid, [], [])
      p.emitUnwindJump()
    else:
      p.f.emitTrap(tcOvf)
    p.f.switchToBlock(ok2Blk)
  let op =
    if isDiv: (if isSigned: opSDiv else: opUDiv)
    else: (if isSigned: opSRem else: opURem)
  result = p.f.emitBinOp(op, a, b)

# --- Set helpers ---

proc setFirstOrd(p: ProcCtx; setTyp: PType): int64 =
  let st = setTyp.skipTypes(abstractPtrs + abstractInst + {tyRange, tyOwned, tySink})
  result = toInt64(firstOrd(p.g.config, st.elementType))

proc genSetScalarMask(p: ProcCtx; setTyp: PType; elemNode: PNode; ty: IrType): ClifVal =
  let first = p.setFirstOrd(setTyp)
  var ev = p.toScalar(p.genExpr(elemNode), ty, false)
  if first != 0:
    ev = p.f.emitBinOp(opISub, ev, p.f.emitIConst(ty, first))
  let one = p.f.emitIConst(ty, 1)
  result = p.f.emitBinOp(opIShl, one, ev)

# --- Call lowering (direct, indirect, closure, sret, shim, compiler intrinsics) ---

proc tryLowerBuiltinCall(p: ProcCtx; s: PSym; n: PNode): tuple[handled: bool, res: ValRep] =
  ## Intercepts C-macro primitives from `nimbase.h` / `sysatomics` / `system`
  ## and lowers them directly to native Cranelift IR instructions.
  let name = if s.loc.snippet.len > 0: s.loc.snippet else: s.name.s
  case name
  of "nimAddInt", "nimAddInt64", "nimSubInt", "nimSubInt64", "nimMulInt", "nimMulInt64":
    if n.len == 4:
      let a = p.toScalar(p.genExpr(n[1]), itI64, true)
      let b = p.toScalar(p.genExpr(n[2]), itI64, true)
      let resPtr = p.toScalar(p.genExpr(n[3]), itI64, false)
      let ovfOp =
        if name.startsWith("nimAdd"): opSAddOvf
        elif name.startsWith("nimSub"): opSSubOvf
        else: opSMulOvf
      let (r, ovf) = p.f.emitOvfOp(ovfOp, a, b)
      p.f.emitStore(r, resPtr, 0'i32)
      return (true, scalarRep(ovf, n.typ, classifyType(p.g.config, n.typ)))
  of "rawProc":
    if n.len == 2:
      let vr = p.genExpr(n[1])
      let (v0, _, _) = p.toPair(vr, classifyType(p.g.config, n[1].typ))
      return (true, scalarRep(v0, n.typ, classifyType(p.g.config, n.typ)))
  of "rawEnv":
    if n.len == 2:
      let vr = p.genExpr(n[1])
      let (_, v1, hasV1) = p.toPair(vr, classifyType(p.g.config, n[1].typ))
      let envV = if hasV1: v1 else: p.f.emitIConst(itI64, 0)
      return (true, scalarRep(envV, n.typ, classifyType(p.g.config, n.typ)))
  of "__atomic_load_n":
    if n.len >= 2:
      let address = p.toScalar(p.genExpr(n[1]), itI64, false)
      let rl = classifyType(p.g.config, n.typ)
      let v = p.f.emitAtomicLoad(rl.scalarTy, address)
      return (true, scalarRep(v, n.typ, rl))
  of "__atomic_store_n":
    if n.len >= 3:
      let address = p.toScalar(p.genExpr(n[1]), itI64, false)
      let al = classifyType(p.g.config, n[2].typ)
      let v = p.toScalar(p.genExpr(n[2]), al.scalarTy, al.isSigned)
      p.f.emitAtomicStore(v, address)
      return (true, voidRep())
  of "__atomic_fetch_add", "__atomic_fetch_sub", "__atomic_fetch_and",
     "__atomic_fetch_or", "__atomic_fetch_xor", "__atomic_exchange_n":
    if n.len >= 3:
      let address = p.toScalar(p.genExpr(n[1]), itI64, false)
      let rl = classifyType(p.g.config, n.typ)
      let v = p.toScalar(p.genExpr(n[2]), rl.scalarTy, rl.isSigned)
      let op =
        case name
        of "__atomic_fetch_add": armwAdd
        of "__atomic_fetch_sub": armwSub
        of "__atomic_fetch_and": armwAnd
        of "__atomic_fetch_or": armwOr
        of "__atomic_fetch_xor": armwXor
        else: armwXchg
      let r = p.f.emitAtomicRmw(op, rl.scalarTy, address, v)
      return (true, scalarRep(r, n.typ, rl))
  of "__atomic_add_fetch", "__atomic_sub_fetch", "__atomic_and_fetch",
     "__atomic_or_fetch", "__atomic_xor_fetch":
    if n.len >= 3:
      let address = p.toScalar(p.genExpr(n[1]), itI64, false)
      let rl = classifyType(p.g.config, n.typ)
      let v = p.toScalar(p.genExpr(n[2]), rl.scalarTy, rl.isSigned)
      let (armwOp, binOp) =
        case name
        of "__atomic_add_fetch": (armwAdd, opIAdd)
        of "__atomic_sub_fetch": (armwSub, opISub)
        of "__atomic_and_fetch": (armwAnd, opBAnd)
        of "__atomic_or_fetch": (armwOr, opBOr)
        else: (armwXor, opBXor)
      let oldV = p.f.emitAtomicRmw(armwOp, rl.scalarTy, address, v)
      let newV = p.f.emitBinOp(binOp, oldV, v)
      return (true, scalarRep(newV, n.typ, rl))
  of "__atomic_compare_exchange_n", "__atomic_compare_exchange":
    if n.len >= 4:
      let address = p.toScalar(p.genExpr(n[1]), itI64, false)
      let expPtr = p.toScalar(p.genExpr(n[2]), itI64, false)
      let isPtrDesired = name == "__atomic_compare_exchange"
      let valTyp =
        if isPtrDesired:
          let pt = n[3].typ.skipTypes(abstractInst)
          if pt.kind in {tyPtr, tyVar, tyRef}: pt.elementType else: pt
        else:
          n[3].typ
      let vl = classifyType(p.g.config, valTyp)
      let valIr = if vl.kind == akScalar: vl.scalarTy else: itI64
      let expVal = p.f.emitLoad(valIr, expPtr, 0'i32)
      let desVal =
        if isPtrDesired:
          let desPtr = p.toScalar(p.genExpr(n[3]), itI64, false)
          p.f.emitLoad(valIr, desPtr, 0'i32)
        else:
          p.toScalar(p.genExpr(n[3]), valIr, vl.isSigned)
      let oldVal = p.f.emitAtomicCas(valIr, address, expVal, desVal)
      let ok = p.f.emitICmp(iccEq, oldVal, expVal)
      let doneBlk = p.f.newBlock()
      let failBlk = p.f.newBlock()
      p.f.emitBrIf(ok, doneBlk, failBlk)
      p.f.switchToBlock(failBlk)
      p.f.emitStore(oldVal, expPtr, 0'i32)
      p.f.emitJump(doneBlk)
      p.f.switchToBlock(doneBlk)
      return (true, scalarRep(ok, n.typ, classifyType(p.g.config, n.typ)))
  of "__atomic_test_and_set":
    if n.len >= 2:
      let address = p.toScalar(p.genExpr(n[1]), itI64, false)
      let one = p.f.emitIConst(itI8, 1)
      let old = p.f.emitAtomicRmw(armwXchg, itI8, address, one)
      return (true, scalarRep(old, n.typ, classifyType(p.g.config, n.typ)))
  of "__atomic_clear":
    if n.len >= 2:
      let address = p.toScalar(p.genExpr(n[1]), itI64, false)
      p.f.emitAtomicStore(p.f.emitIConst(itI8, 0), address)
      return (true, voidRep())
  of "__atomic_thread_fence", "__atomic_signal_fence":
    p.f.emitFence()
    return (true, voidRep())
  of "__atomic_is_lock_free", "__atomic_always_lock_free":
    let rl = classifyType(p.g.config, n.typ)
    return (true, scalarRep(p.f.emitIConst(rl.scalarTy, 1), n.typ, rl))
  of "__builtin_popcount", "__builtin_popcountl", "__builtin_popcountll":
    if n.len == 2:
      let al = classifyType(p.g.config, n[1].typ)
      let rl = classifyType(p.g.config, n.typ)
      let v = p.toScalar(p.genExpr(n[1]), al.scalarTy, false)
      let r = p.f.emitBitOp(boPopcnt, v)
      return (true, scalarRep(p.coerceInt(r, rl.scalarTy, rl.isSigned), n.typ, rl))
  of "__builtin_clz", "__builtin_clzl", "__builtin_clzll":
    if n.len == 2:
      let al = classifyType(p.g.config, n[1].typ)
      let rl = classifyType(p.g.config, n.typ)
      let v = p.toScalar(p.genExpr(n[1]), al.scalarTy, false)
      let r = p.f.emitBitOp(boClz, v)
      return (true, scalarRep(p.coerceInt(r, rl.scalarTy, rl.isSigned), n.typ, rl))
  of "__builtin_ctz", "__builtin_ctzl", "__builtin_ctzll":
    if n.len == 2:
      let al = classifyType(p.g.config, n[1].typ)
      let rl = classifyType(p.g.config, n.typ)
      let v = p.toScalar(p.genExpr(n[1]), al.scalarTy, false)
      let r = p.f.emitBitOp(boCtz, v)
      return (true, scalarRep(p.coerceInt(r, rl.scalarTy, rl.isSigned), n.typ, rl))
  of "__builtin_bswap16", "__builtin_bswap32", "__builtin_bswap64":
    if n.len == 2:
      let al = classifyType(p.g.config, n[1].typ)
      let rl = classifyType(p.g.config, n.typ)
      let v = p.toScalar(p.genExpr(n[1]), al.scalarTy, false)
      let r = p.f.emitBitOp(boBswap, v)
      return (true, scalarRep(p.coerceInt(r, rl.scalarTy, rl.isSigned), n.typ, rl))
  of "__builtin_trap":
    p.f.emitTrap(tcUnreachable)
    return (true, voidRep())
  else:
    discard
  result = (false, voidRep())

proc lowerNimDivModInt(p: ProcCtx; isDiv: bool; n: PNode): ValRep =
  let a = p.toScalar(p.genExpr(n[1]), itI64, true)
  let b = p.toScalar(p.genExpr(n[2]), itI64, true)
  let resPtr = p.toScalar(p.genExpr(n[3]), itI64, false)
  let ovfVar = p.f.newVar(itI8)
  let minVal = p.f.emitIConst(itI64, low(int64))
  let neg1 = p.f.emitIConst(itI64, -1'i64)
  let isOvf = p.f.emitBinOp(opBAnd, p.f.emitICmp(iccEq, a, minVal), p.f.emitICmp(iccEq, b, neg1))
  let ovfBlk = p.f.newBlock()
  let okBlk = p.f.newBlock()
  let doneBlk = p.f.newBlock()
  p.f.emitBrIf(isOvf, ovfBlk, okBlk)
  p.f.switchToBlock(ovfBlk)
  p.f.emitVarSet(ovfVar, p.f.emitIConst(itI8, 1))
  p.f.emitJump(doneBlk)
  p.f.switchToBlock(okBlk)
  let r = p.f.emitBinOp(if isDiv: opSDiv else: opSRem, a, b)
  p.f.emitStore(r, resPtr, 0'i32)
  p.f.emitVarSet(ovfVar, p.f.emitIConst(itI8, 0))
  p.f.emitJump(doneBlk)
  p.f.switchToBlock(doneBlk)
  result = scalarRep(p.f.emitVarGet(ovfVar), n.typ, classifyType(p.g.config, n.typ))

proc genNormalCall(p: ProcCtx; n: PNode): ValRep =
  let callee = n[0]
  # Check direct builtin/intrinsic intercepts
  if callee.kind == nkSym:
    let s = callee.sym
    let rawName = if s.loc.snippet.len > 0: s.loc.snippet else: s.name.s
    if rawName in ["nimModInt", "nimModInt64"] and n.len == 4:
      return p.lowerNimDivModInt(false, n)
    if rawName in ["nimDivInt", "nimDivInt64"] and n.len == 4:
      return p.lowerNimDivModInt(true, n)
    let (handled, res) = p.tryLowerBuiltinCall(s, n)
    if handled:
      return res

  let rawCalleeTyp =
    if callee.typ != nil: callee.typ
    elif callee.kind == nkSym: callee.sym.typ
    else: nil
  if rawCalleeTyp == nil:
    return voidRep()
  let calleeTyp = rawCalleeTyp.skipTypes(abstractInst)
  var formalTypes: seq[PType] = @[]
  if calleeTyp.kind == tyProc:
    for _, pt in calleeTyp.paramTypes:
      formalTypes.add pt
  var extraTypes: seq[PType] = @[]
  if n.len - 1 > formalTypes.len:
    for i in formalTypes.len + 1 ..< n.len:
      extraTypes.add n[i].typ

  # Determine direct vs shim vs indirect/closure call
  var isDirect = false
  var directFid = InvalidFunc
  var sigId = SigId(0)
  var sig: ClifSig
  var retLayout: TypeLayout
  var paramLayouts: seq[TypeLayout]
  var hasSret = false
  var hasEnv = false
  var calleePtr = InvalidVal
  var envPtr = InvalidVal

  if callee.kind == nkSym and callee.sym.kind in routineKinds:
    let s = callee.sym
    if sfImportc in s.flags and needsCShimProc(p.g.config, s):
      let sh = p.g.getShimProc(s, extraTypes)
      isDirect = true
      directFid = sh.fid
      sig = sh.sig
      retLayout = sh.retLayout
      paramLayouts = sh.paramLayouts
      hasSret = sh.hasSret
    else:
      let built = buildProcSig(p.g.config, p.g.ir, s.typ,
                               s.typ.callConv == ccClosure, extraTypes)
      isDirect = true
      directFid = declareOrQueueProc(p.g, s, p.idgen)
      sigId = built.sigId
      sig = built.sig
      retLayout = built.retLayout
      paramLayouts = built.paramLayouts
      hasSret = built.hasSret
      hasEnv = built.hasEnv
      if hasEnv:
        envPtr = p.f.emitIConst(itI64, 0)
  else:
    let isClos = calleeTyp.kind == tyProc and calleeTyp.callConv == ccClosure
    let built = buildProcSig(p.g.config, p.g.ir, calleeTyp, isClos, extraTypes)
    sigId = built.sigId
    sig = built.sig
    retLayout = built.retLayout
    paramLayouts = built.paramLayouts
    hasSret = built.hasSret
    hasEnv = built.hasEnv
    let cVr = p.genExpr(callee)
    if isClos:
      let (fnP, envP, _) = p.toPair(cVr, classifyType(p.g.config, calleeTyp))
      calleePtr = fnP
      envPtr = envP
    else:
      calleePtr = p.toScalar(cVr, itI64, false)

  # Prepare arguments
  var args: seq[ClifVal] = @[]
  var sretSlotAddr = InvalidVal
  if hasSret:
    let slot = p.f.newSlot(max(1, retLayout.size), max(1, retLayout.align))
    sretSlotAddr = p.f.emitStackAddr(slot, 0'i32)
    args.add sretSlotAddr

  for i in 1 ..< n.len:
    let argNode = n[i]
    let pIdx = i - 1
    let formalT = if pIdx < formalTypes.len: formalTypes[pIdx] else: argNode.typ
    let pl = if pIdx < paramLayouts.len: paramLayouts[pIdx] else: classifyType(p.g.config, formalT)
    case pl.kind
    of akVoid:
      discard p.genExpr(argNode)
    of akScalar:
      if formalT != nil and formalT.skipTypes(abstractInst).kind in {tyVar, tyLent}:
        if argNode.kind in {nkHiddenAddr, nkAddr}:
          args.add p.genAddr(argNode[0])
        elif argNode.typ != nil and argNode.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}:
          if argNode.kind == nkSym and argNode.sym.id in p.locals and p.locals[argNode.sym.id].kind == lkPtr:
            args.add p.f.emitVarGet(p.locals[argNode.sym.id].varId)
          else:
            args.add p.toScalar(p.genExpr(argNode), itI64, false)
        else:
          args.add p.genAddr(argNode)
      else:
        let av = p.genExpr(argNode)
        args.add p.toScalar(av, pl.scalarTy, pl.isSigned)
    of akRegPair:
      if pl.isOpenArray:
        let (dPtr, dLen) = p.genOpenArrayPair(argNode)
        args.add dPtr
        args.add dLen
      else:
        let av = p.genExpr(argNode)
        let (v0, v1, hasV1) = p.toPair(av, pl)
        args.add p.coerceInt(v0, pl.regTypes[0], false)
        if hasV1 and pl.regTypes.len >= 2:
          args.add p.coerceInt(v1, pl.regTypes[1], false)
    of akMemory:
      let av = p.genExpr(argNode)
      if av.kind == vrMem:
        # Copy to stack temp so callee mutation cannot clobber caller value
        let slot = p.f.newSlot(max(1, pl.size), max(1, pl.align))
        let dst = p.f.emitStackAddr(slot, 0'i32)
        p.f.emitMemCpy(dst, av.val, uint32(max(1, pl.size)))
        args.add dst
      else:
        args.add p.toAddr(av, pl)

  if hasEnv:
    args.add (if envPtr != InvalidVal: envPtr else: p.f.emitIConst(itI64, 0))

  # Ensure arg count matches signature exactly (pad/trim safely if varargs edge case)
  let actualSig = if isDirect: p.g.ir.sigs[p.g.ir.funcs[directFid.int].sigId.int] else: sig
  while args.len < actualSig.params.len:
    let pt = actualSig.params[args.len]
    args.add (if pt == itF32: p.f.emitF32Const(0.0'f32)
              elif pt == itF64: p.f.emitF64Const(0.0'f64)
              else: p.f.emitIConst(pt, 0))
  if args.len > actualSig.params.len:
    args.setLen(actualSig.params.len)
  for i in 0 ..< args.len:
    if p.f.valType(args[i]) != actualSig.params[i]:
      args[i] = p.coerceInt(args[i], actualSig.params[i], false)

  let rets =
    if isDirect:
      p.f.emitCall(directFid, args, actualSig.rets)
    else:
      p.f.emitCallIndirect(sigId, calleePtr, args, actualSig.rets)

  if p.callCanRaise(callee):
    p.emitErrorCheck()

  let retTyp = n.typ
  if hasSret:
    return memRep(sretSlotAddr, retLayout.size, retTyp, retLayout)
  elif retLayout.kind == akVoid or rets.len == 0:
    return voidRep()
  elif retLayout.kind == akScalar:
    return scalarRep(p.coerceInt(rets[0], retLayout.scalarTy, retLayout.isSigned), retTyp, retLayout)
  else:
    if rets.len >= 2:
      return pairRep(rets[0], rets[1], true, retTyp, retLayout)
    else:
      return pairRep(rets[0], InvalidVal, false, retTyp, retLayout)

# --- Magic lowering ---

proc genMagicCall(p: ProcCtx; n: PNode; m: TMagic): ValRep =
  let resT = n.typ
  let resL = classifyType(p.g.config, resT)
  case m
  of mAddI, mSubI, mMulI:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, true)
    let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, true)
    let op = case m
      of mAddI: opIAdd
      of mSubI: opISub
      else: opIMul
    let r = p.emitCheckedIntBinOp(op, a, b, true, optOverflowCheck in p.options)
    return scalarRep(r, resT, resL)
  of mDivI, mModI:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, true)
    let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, true)
    let r = p.emitCheckedDivRem(m == mDivI, true, a, b)
    return scalarRep(r, resT, resL)
  of mAddU, mSubU, mMulU:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, false)
    let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, false)
    let op = case m
      of mAddU: opIAdd
      of mSubU: opISub
      else: opIMul
    return scalarRep(p.f.emitBinOp(op, a, b), resT, resL)
  of mDivU, mModU:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, false)
    let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, false)
    return scalarRep(p.emitCheckedDivRem(m == mDivU, false, a, b), resT, resL)
  of mAddF64, mSubF64, mMulF64, mDivF64:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, false)
    let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, false)
    let op = case m
      of mAddF64: opFAdd
      of mSubF64: opFSub
      of mMulF64: opFMul
      else: opFDiv
    return scalarRep(p.f.emitBinOp(op, a, b), resT, resL)
  of mUnaryPlusI, mUnaryPlusF64:
    return p.genExpr(n[1])
  of mUnaryMinusI, mUnaryMinusI64:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, true)
    let zero = p.f.emitIConst(resL.scalarTy, 0)
    let r = p.emitCheckedIntBinOp(opISub, zero, a, true, optOverflowCheck in p.options)
    return scalarRep(r, resT, resL)
  of mUnaryMinusF64:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, false)
    return scalarRep(p.f.emitUnOp(opFNeg, a), resT, resL)
  of mAbsI:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, true)
    let zero = p.f.emitIConst(resL.scalarTy, 0)
    let isNeg = p.f.emitICmp(iccSlt, a, zero)
    let negA = p.emitCheckedIntBinOp(opISub, zero, a, true, optOverflowCheck in p.options)
    return scalarRep(p.f.emitSelect(isNeg, negA, a), resT, resL)
  of mBitandI, mBitorI, mBitxorI, mShlI, mShrI, mAshrI:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, resL.isSigned)
    let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, false)
    let op = case m
      of mBitandI: opBAnd
      of mBitorI: opBOr
      of mBitxorI: opBXor
      of mShlI: opIShl
      of mShrI: opUShr
      else: opSShr
    return scalarRep(p.f.emitBinOp(op, a, b), resT, resL)
  of mBitnotI:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, resL.isSigned)
    return scalarRep(p.f.emitUnOp(opBNot, a), resT, resL)
  of mNot:
    let a = p.toBoolI8(p.toScalar(p.genExpr(n[1]), itI8, false))
    let one = p.f.emitIConst(itI8, 1)
    return scalarRep(p.f.emitBinOp(opBXor, a, one), resT, resL)
  of mXor:
    let a = p.toBoolI8(p.toScalar(p.genExpr(n[1]), itI8, false))
    let b = p.toBoolI8(p.toScalar(p.genExpr(n[2]), itI8, false))
    return scalarRep(p.f.emitBinOp(opBXor, a, b), resT, resL)
  of mAnd:
    # Short-circuit logical AND
    let resVar = p.f.newVar(itI8)
    let a = p.toBoolI8(p.toScalar(p.genExpr(n[1]), itI8, false))
    let rhsBlk = p.f.newBlock()
    let falseBlk = p.f.newBlock()
    let mergeBlk = p.f.newBlock()
    p.f.emitBrIf(a, rhsBlk, falseBlk)
    p.f.switchToBlock(falseBlk)
    p.f.emitVarSet(resVar, p.f.emitIConst(itI8, 0))
    p.f.emitJump(mergeBlk)
    p.f.switchToBlock(rhsBlk)
    let b = p.toBoolI8(p.toScalar(p.genExpr(n[2]), itI8, false))
    p.f.emitVarSet(resVar, b)
    p.f.emitJump(mergeBlk)
    p.f.switchToBlock(mergeBlk)
    return scalarRep(p.f.emitVarGet(resVar), resT, resL)
  of mOr:
    # Short-circuit logical OR
    let resVar = p.f.newVar(itI8)
    let a = p.toBoolI8(p.toScalar(p.genExpr(n[1]), itI8, false))
    let trueBlk = p.f.newBlock()
    let rhsBlk = p.f.newBlock()
    let mergeBlk = p.f.newBlock()
    p.f.emitBrIf(a, trueBlk, rhsBlk)
    p.f.switchToBlock(trueBlk)
    p.f.emitVarSet(resVar, p.f.emitIConst(itI8, 1))
    p.f.emitJump(mergeBlk)
    p.f.switchToBlock(rhsBlk)
    let b = p.toBoolI8(p.toScalar(p.genExpr(n[2]), itI8, false))
    p.f.emitVarSet(resVar, b)
    p.f.emitJump(mergeBlk)
    p.f.switchToBlock(mergeBlk)
    return scalarRep(p.f.emitVarGet(resVar), resT, resL)
  of mEqI, mLeI, mLtI, mLeU, mLtU, mEqEnum, mLeEnum, mLtEnum,
     mEqCh, mLeCh, mLtCh, mEqB, mLeB, mLtB, mEqRef, mLePtr, mLtPtr:
    let al = classifyType(p.g.config, n[1].typ)
    let bl = classifyType(p.g.config, n[2].typ)
    let cmpTy =
      if al.kind == akScalar and bl.kind == akScalar:
        if irTypeBytes(al.scalarTy) >= irTypeBytes(bl.scalarTy): al.scalarTy else: bl.scalarTy
      else: itI64
    let isSigned = m in {mEqI, mLeI, mLtI} or (m in {mEqEnum, mLeEnum, mLtEnum} and al.isSigned)
    let a = p.toScalar(p.genExpr(n[1]), cmpTy, isSigned)
    let b = p.toScalar(p.genExpr(n[2]), cmpTy, isSigned)
    let cc = case m
      of mEqI, mEqEnum, mEqCh, mEqB, mEqRef: iccEq
      of mLeI: iccSle
      of mLtI: iccSlt
      of mLeEnum: (if al.isSigned: iccSle else: iccUle)
      of mLtEnum: (if al.isSigned: iccSlt else: iccUlt)
      of mLeU, mLeCh, mLeB, mLePtr: iccUle
      else: iccUlt
    return scalarRep(p.f.emitICmp(cc, a, b), resT, resL)
  of mEqF64, mLeF64, mLtF64:
    let al = classifyType(p.g.config, n[1].typ)
    let fty = if al.scalarTy == itF32: itF32 else: itF64
    let a = p.toScalar(p.genExpr(n[1]), fty, false)
    let b = p.toScalar(p.genExpr(n[2]), fty, false)
    let cc = case m
      of mEqF64: fccEq
      of mLeF64: fccLe
      else: fccLt
    return scalarRep(p.f.emitFCmp(cc, a, b), resT, resL)
  of mEqProc:
    let al = classifyType(p.g.config, n[1].typ)
    if al.isClosure:
      let (a0, a1, _) = p.toPair(p.genExpr(n[1]), al)
      let (b0, b1, _) = p.toPair(p.genExpr(n[2]), al)
      let c0 = p.f.emitICmp(iccEq, a0, b0)
      let c1 = p.f.emitICmp(iccEq, a1, b1)
      return scalarRep(p.f.emitBinOp(opBAnd, c0, c1), resT, resL)
    else:
      let a = p.toScalar(p.genExpr(n[1]), itI64, false)
      let b = p.toScalar(p.genExpr(n[2]), itI64, false)
      return scalarRep(p.f.emitICmp(iccEq, a, b), resT, resL)
  of mEqCString:
    let (_, fid) = getCompilerProcFunc(p.g, "eqCstrings", p.idgen)
    let a = p.toScalar(p.genExpr(n[1]), itI64, false)
    let b = p.toScalar(p.genExpr(n[2]), itI64, false)
    if fid != InvalidFunc:
      return scalarRep(p.f.emitCall(fid, [a, b], [itI8])[0], resT, resL)
    let cmp = p.f.emitCall(p.g.getLibcFunc("strcmp", [itI64, itI64], [itI32]), [a, b], [itI32])[0]
    return scalarRep(p.f.emitICmp(iccEq, cmp, p.f.emitIConst(itI32, 0)), resT, resL)
  of mEqStr, mLeStr, mLtStr:
    let fname = case m
      of mEqStr: "eqStrings"
      of mLeStr: "leStrings"
      else: "ltStrings"
    let (_, fid) = getCompilerProcFunc(p.g, fname, p.idgen)
    let sl = classifyType(p.g.config, n[1].typ)
    let (a0, a1, _) = p.toPair(p.genExpr(n[1]), sl)
    let (b0, b1, _) = p.toPair(p.genExpr(n[2]), sl)
    if fid != InvalidFunc:
      return scalarRep(p.f.emitCall(fid, [a0, a1, b0, b1], [itI8])[0], resT, resL)
    return scalarRep(p.f.emitIConst(itI8, 0), resT, resL)
  of mMinI, mMaxI:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, resL.isSigned)
    let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, resL.isSigned)
    let cc = if m == mMinI: (if resL.isSigned: iccSlt else: iccUlt)
             else: (if resL.isSigned: iccSgt else: iccUgt)
    let cond = p.f.emitICmp(cc, a, b)
    return scalarRep(p.f.emitSelect(cond, a, b), resT, resL)
  of mSucc, mPred:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, resL.isSigned)
    let step = if n.len >= 3: p.toScalar(p.genExpr(n[2]), resL.scalarTy, resL.isSigned)
               else: p.f.emitIConst(resL.scalarTy, 1)
    let op = if m == mSucc: opIAdd else: opISub
    let r = p.emitCheckedIntBinOp(op, a, step, resL.isSigned, optOverflowCheck in p.options)
    return scalarRep(r, resT, resL)
  of mInc, mDec:
    let lhs = n[1]
    let ll = classifyType(p.g.config, lhs.typ)
    let cur = p.toScalar(p.genExpr(lhs), ll.scalarTy, ll.isSigned)
    let step = if n.len >= 3: p.toScalar(p.genExpr(n[2]), ll.scalarTy, ll.isSigned)
               else: p.f.emitIConst(ll.scalarTy, 1)
    let op = if m == mInc: opIAdd else: opISub
    let updated = p.emitCheckedIntBinOp(op, cur, step, ll.isSigned, optOverflowCheck in p.options)
    p.assignToNode(lhs, scalarRep(updated, lhs.typ, ll))
    return voidRep()
  of mOrd, mChr:
    let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, resL.isSigned)
    return scalarRep(a, resT, resL)
  of mSizeOf:
    let t = n[1].typ.skipTypes({tyTypeDesc})
    let l = classifyType(p.g.config, t)
    return scalarRep(p.f.emitIConst(resL.scalarTy, int64(max(0, l.size))), resT, resL)
  of mAlignOf:
    let t = n[1].typ.skipTypes({tyTypeDesc})
    let l = classifyType(p.g.config, t)
    return scalarRep(p.f.emitIConst(resL.scalarTy, int64(max(1, l.align))), resT, resL)
  of mOffsetOf:
    var off = 0
    if n[1].kind in {nkDotExpr, nkCheckedFieldExpr}:
      let dot = if n[1].kind == nkCheckedFieldExpr: n[1][0] else: n[1]
      if dot.len >= 2 and dot[1].kind == nkSym:
        off = getFieldOffset(p.g.config, dot[0].typ, dot[1].sym)
    return scalarRep(p.f.emitIConst(resL.scalarTy, int64(off)), resT, resL)
  of mLow:
    let t = n[1].typ.skipTypes(abstractVar + {tyTypeDesc})
    let val =
      if t.kind in {tySequence, tyString, tyOpenArray, tyVarargs, tyCstring}: 0'i64
      elif t.kind == tyArray: toInt64(firstOrd(p.g.config, t.indexType))
      else: toInt64(firstOrd(p.g.config, t))
    return scalarRep(p.f.emitIConst(resL.scalarTy, val), resT, resL)
  of mHigh, mLengthOpenArray, mLengthStr, mLengthArray, mLengthSeq:
    let arg = n[1]
    let t = arg.typ.skipTypes(abstractVar + {tyTypeDesc, tyRange, tyOwned, tySink})
    var lenVal = InvalidVal
    case t.kind
    of tyArray:
      if m == mHigh:
        return scalarRep(p.f.emitIConst(resL.scalarTy, toInt64(lastOrd(p.g.config, t.indexType))), resT, resL)
      else:
        return scalarRep(p.f.emitIConst(resL.scalarTy, toInt64(lengthOrd(p.g.config, t.indexType))), resT, resL)
    of tyString, tySequence:
      let (slen, _, _) = p.toPair(p.genExpr(arg), classifyType(p.g.config, t))
      lenVal = slen
    of tyOpenArray, tyVarargs:
      let (_, olen) = p.genOpenArrayPair(arg)
      lenVal = olen
    of tyCstring:
      let cs = p.toScalar(p.genExpr(arg), itI64, false)
      let (_, lenFid) = getCompilerProcFunc(p.g, "nimCStrLen", p.idgen)
      lenVal = if lenFid != InvalidFunc: p.f.emitCall(lenFid, [cs], [itI64])[0]
               else: p.f.emitCall(p.g.getLibcFunc("strlen", [itI64], [itI64]), [cs], [itI64])[0]
    else:
      return scalarRep(p.f.emitIConst(resL.scalarTy, toInt64(lastOrd(p.g.config, t))), resT, resL)
    if m == mHigh:
      lenVal = p.f.emitBinOp(opISub, lenVal, p.f.emitIConst(itI64, 1))
    return scalarRep(p.coerceInt(lenVal, resL.scalarTy, resL.isSigned), resT, resL)
  of mIsNil:
    let al = classifyType(p.g.config, n[1].typ)
    let vr = p.genExpr(n[1])
    let ptrVal =
      if al.isClosure: p.toPair(vr, al).v0
      elif al.isString or al.isSeq: p.toPair(vr, al).v1
      else: p.toScalar(vr, itI64, false)
    let isN = p.f.emitICmp(iccEq, ptrVal, p.f.emitIConst(itI64, 0))
    return scalarRep(isN, resT, resL)
  of mDefault, mZeroDefault:
    return p.zeroVal(resT)
  of mWasMoved:
    var lhs = n[1]
    if lhs.kind in {nkAddr, nkHiddenAddr}: lhs = lhs[0]
    let lhsBase = if lhs.typ != nil: lhs.typ.skipTypes(abstractInst) else: nil
    let valT =
      if lhsBase != nil and lhsBase.kind in {tyVar, tyLent}: lhsBase.elementType
      else: lhs.typ
    let vl = classifyType(p.g.config, valT)
    if vl.kind != akVoid:
      if lhs.kind == nkSym and lhs.sym.id in p.locals and p.locals[lhs.sym.id].kind == lkVar:
        let loc = p.locals[lhs.sym.id]
        p.f.emitVarSet(loc.varId, p.toScalar(p.zeroVal(valT), loc.layout.scalarTy, loc.layout.isSigned))
      elif lhs.kind == nkSym and lhs.sym.id in p.locals and p.locals[lhs.sym.id].kind == lkOpenArray:
        let loc = p.locals[lhs.sym.id]
        p.f.emitVarSet(loc.varId, p.f.emitIConst(itI64, 0))
        p.f.emitVarSet(loc.lenVarId, p.f.emitIConst(itI64, 0))
      else:
        let dstAddr = p.genAddr(lhs)
        p.storeVal(dstAddr, p.zeroVal(valT), vl)
    return voidRep()
  of mMove:
    if n.len == 4:
      # 3-arg form generated by liftdestructors for string/seq `=sink`:
      # move(dest, src, destroyCall(dest))
      var destNode = n[1]
      if destNode.kind in {nkAddr, nkHiddenAddr}: destNode = destNode[0]
      let destAddr = p.genAddr(destNode)
      let destT = destNode.typ.skipTypes(abstractVar + abstractInst + {tyRange, tyOwned, tySink})
      let srcT = n[2].typ.skipTypes(abstractVar + abstractInst + {tyRange, tyOwned, tySink})
      let srcL = classifyType(p.g.config, srcT)
      let rawSrc = p.genExpr(n[2])
      let srcVal =
        if n[2].typ != nil and n[2].typ.skipTypes(abstractInst).kind in {tyVar, tyLent} and
           rawSrc.kind == vrScalar and srcL.kind != akScalar:
          memRep(rawSrc.val, srcL.size, srcT, srcL)
        else:
          rawSrc
      if p.g.config.usesSso() and destT.kind == tyString:
        p.genStmt(n[3])
        p.storeVal(destAddr, srcVal, classifyType(p.g.config, destT))
      else:
        let dstP = p.f.emitLoad(itI64, destAddr, 8'i32)
        let (srcLen, srcP, _) = p.toPair(srcVal, srcL)
        let neq = p.f.emitICmp(iccNe, dstP, srcP)
        let dtorBlk = p.f.newBlock()
        let contBlk = p.f.newBlock()
        p.f.emitBrIf(neq, dtorBlk, contBlk)
        p.f.switchToBlock(dtorBlk)
        p.genStmt(n[3])
        if not p.f.isTerminated: p.f.emitJump(contBlk)
        p.f.switchToBlock(contBlk)
        p.f.emitStore(srcLen, destAddr, 0'i32)
        p.f.emitStore(srcP, destAddr, 8'i32)
      return voidRep()
    else:
      # 1-arg user `move(x)`: copy value out, then zero `x`
      var srcNode = n[1]
      if srcNode.kind in {nkAddr, nkHiddenAddr}: srcNode = srcNode[0]
      let srcBase = if srcNode.typ != nil: srcNode.typ.skipTypes(abstractInst) else: nil
      let valT =
        if srcBase != nil and srcBase.kind in {tyVar, tyLent}: srcBase.elementType
        else: srcNode.typ
      let vl = classifyType(p.g.config, valT)
      if vl.kind == akVoid:
        return voidRep()
      var movedRep: ValRep
      if srcNode.kind == nkSym and srcNode.sym.id in p.locals and p.locals[srcNode.sym.id].kind == lkVar:
        let loc = p.locals[srcNode.sym.id]
        let cur = p.f.emitVarGet(loc.varId)
        movedRep = scalarRep(cur, valT, vl)
        p.f.emitVarSet(loc.varId, p.toScalar(p.zeroVal(valT), loc.layout.scalarTy, loc.layout.isSigned))
      else:
        let srcAddr = p.genAddr(srcNode)
        if vl.kind == akScalar:
          let cur = p.f.emitLoad(vl.scalarTy, srcAddr, 0'i32)
          movedRep = scalarRep(cur, valT, vl)
        elif vl.kind == akRegPair:
          let (v0, v1, hasV1) = p.toPair(memRep(srcAddr, vl.size, valT, vl), vl)
          movedRep = pairRep(v0, v1, hasV1, valT, vl)
        else:
          let tmpSlot = p.f.newSlot(max(1, vl.size), max(1, vl.align))
          let tmpAddr = p.f.emitStackAddr(tmpSlot, 0'i32)
          p.f.emitMemCpy(tmpAddr, srcAddr, uint32(max(1, vl.size)))
          movedRep = memRep(tmpAddr, vl.size, valT, vl)
        p.storeVal(srcAddr, p.zeroVal(valT), vl)
      return movedRep
  of mEnsureMove, mUnown, mIsolate:
    return p.genExpr(n[1])
  of mSwap:
    let lhs = n[1]
    let rhs = n[2]
    let lt = classifyType(p.g.config, lhs.typ)
    let slot = p.f.newSlot(max(1, lt.size), max(1, lt.align))
    let tmpAddr = p.f.emitStackAddr(slot, 0'i32)
    let aAddr = p.genAddr(lhs)
    let bAddr = p.genAddr(rhs)
    p.f.emitMemCpy(tmpAddr, aAddr, uint32(max(1, lt.size)))
    p.f.emitMemCpy(aAddr, bAddr, uint32(max(1, lt.size)))
    p.f.emitMemCpy(bAddr, tmpAddr, uint32(max(1, lt.size)))
    return voidRep()
  of mAddr:
    return scalarRep(p.genAddr(n[1]), resT, resL)
  of mNew, mNewFinalize:
    # `new(x)` -> allocate ref payload via `nimNewObj`, set `m_type` if needed, assign to `x`
    let dest = n[1]
    let refT = dest.typ.skipTypes(abstractVar + {tyOwned})
    let elemT = refT.elementType.skipTypes(abstractInst)
    let el = classifyType(p.g.config, elemT)
    let (_, newObjFid) = getCompilerProcFunc(p.g, "nimNewObj", p.idgen)
    var objPtr: ClifVal
    if newObjFid != InvalidFunc:
      objPtr = p.f.emitCall(newObjFid, [p.f.emitIConst(itI64, int64(max(1, el.size))),
                                        p.f.emitIConst(itI64, int64(max(1, el.align)))], [itI64])[0]
    else:
      objPtr = p.f.emitCall(p.g.getLibcFunc("calloc", [itI64, itI64], [itI64]),
                            [p.f.emitIConst(itI64, 1), p.f.emitIConst(itI64, int64(max(1, el.size)))], [itI64])[0]
    if el.hasMType:
      let rtti = genTypeInfoV2Data(p.g, elemT, n.info, p.idgen)
      if rtti != InvalidData:
        p.f.emitStore(p.f.emitDataAddr(rtti), objPtr, 0'i32)
    p.assignToNode(dest, scalarRep(objPtr, refT, classifyType(p.g.config, refT)))
    return voidRep()
  of mNewString:
    let (_, fid) = getCompilerProcFunc(p.g, "mnewString", p.idgen)
    let lenV = p.toScalar(p.genExpr(n[1]), itI64, true)
    if fid != InvalidFunc:
      let rets = p.f.emitCall(fid, [lenV], [itI64, itI64])
      return pairRep(rets[0], rets[1], true, resT, resL)
    return p.zeroVal(resT)
  of mNewStringOfCap:
    let (_, fid) = getCompilerProcFunc(p.g, "rawNewString", p.idgen)
    let capV = p.toScalar(p.genExpr(n[1]), itI64, true)
    if fid != InvalidFunc:
      let rets = p.f.emitCall(fid, [capV], [itI64, itI64])
      return pairRep(rets[0], rets[1], true, resT, resL)
    return p.zeroVal(resT)
  of mSetLengthStr:
    let (_, fid) = getCompilerProcFunc(p.g, "setLengthStrV2", p.idgen)
    let strAddr = p.genAddr(n[1])
    let newLen = p.toScalar(p.genExpr(n[2]), itI64, true)
    if fid != InvalidFunc:
      discard p.f.emitCall(fid, [strAddr, newLen], [])
    return voidRep()
  of mAppendStrCh:
    let (_, fid) = getCompilerProcFunc(p.g, "nimAddCharV1", p.idgen)
    let strAddr = p.genAddr(n[1])
    let ch = p.toScalar(p.genExpr(n[2]), itI8, false)
    if fid != InvalidFunc:
      discard p.f.emitCall(fid, [strAddr, ch], [])
    return voidRep()
  of mAppendStrStr:
    let (_, prepFid) = getCompilerProcFunc(p.g, "prepareAdd", p.idgen)
    let (_, appFid) = getCompilerProcFunc(p.g, "appendString", p.idgen)
    let destAddr = p.genAddr(n[1])
    let (s0, s1, _) = p.toPair(p.genExpr(n[2]), classifyType(p.g.config, n[2].typ))
    if prepFid != InvalidFunc:
      discard p.f.emitCall(prepFid, [destAddr, s0], [])
    if appFid != InvalidFunc:
      discard p.f.emitCall(appFid, [destAddr, s0, s1], [])
    return voidRep()
  of mConStrStr:
    # Concatenation of 1+ strings/chars: allocate via rawNewString(totalLen), append each!
    let (_, rawFid) = getCompilerProcFunc(p.g, "rawNewString", p.idgen)
    let (_, appStrFid) = getCompilerProcFunc(p.g, "appendString", p.idgen)
    let (_, appChFid) = getCompilerProcFunc(p.g, "appendChar", p.idgen)
    var evaled: seq[tuple[isChar: bool, chVal: ClifVal, s0, s1: ClifVal]] = @[]
    var totalLen = p.f.emitIConst(itI64, 0)
    for i in 1 ..< n.len:
      let argT = n[i].typ.skipTypes(abstractVarRange)
      if argT.kind == tyChar:
        let ch = p.toScalar(p.genExpr(n[i]), itI8, false)
        evaled.add (true, ch, InvalidVal, InvalidVal)
        totalLen = p.f.emitBinOp(opIAdd, totalLen, p.f.emitIConst(itI64, 1))
      else:
        let (s0, s1, _) = p.toPair(p.genExpr(n[i]), classifyType(p.g.config, argT))
        evaled.add (false, InvalidVal, s0, s1)
        totalLen = p.f.emitBinOp(opIAdd, totalLen, s0)
    let slot = p.f.newSlot(16, 8)
    let dstAddr = p.f.emitStackAddr(slot, 0'i32)
    if rawFid != InvalidFunc:
      let r = p.f.emitCall(rawFid, [totalLen], [itI64, itI64])
      p.f.emitStore(r[0], dstAddr, 0'i32)
      p.f.emitStore(r[1], dstAddr, 8'i32)
    else:
      p.f.emitStore(p.f.emitIConst(itI64, 0), dstAddr, 0'i32)
      p.f.emitStore(p.f.emitIConst(itI64, 0), dstAddr, 8'i32)
    for item in evaled:
      if item.isChar:
        if appChFid != InvalidFunc:
          discard p.f.emitCall(appChFid, [dstAddr, item.chVal], [])
      else:
        if appStrFid != InvalidFunc:
          discard p.f.emitCall(appStrFid, [dstAddr, item.s0, item.s1], [])
    let r0 = p.f.emitLoad(itI64, dstAddr, 0'i32)
    let r1 = p.f.emitLoad(itI64, dstAddr, 8'i32)
    return pairRep(r0, r1, true, resT, resL)
  of mCStrToStr:
    let (_, fid) = getCompilerProcFunc(p.g, "cstrToNimstr", p.idgen)
    let cs = p.toScalar(p.genExpr(n[1]), itI64, false)
    if fid != InvalidFunc:
      let r = p.f.emitCall(fid, [cs], [itI64, itI64])
      return pairRep(r[0], r[1], true, resT, resL)
    return p.zeroVal(resT)
  of mStrToStr:
    return p.genExpr(n[1])
  of mCharToStr:
    let (_, fid) = getCompilerProcFunc(p.g, "nimCharToStr", p.idgen)
    let ch = p.toScalar(p.genExpr(n[1]), itI8, false)
    if fid != InvalidFunc:
      let r = p.f.emitCall(fid, [ch], [itI64, itI64])
      return pairRep(r[0], r[1], true, resT, resL)
    let (_, rawFid) = getCompilerProcFunc(p.g, "rawNewString", p.idgen)
    let (_, appChFid) = getCompilerProcFunc(p.g, "appendChar", p.idgen)
    if rawFid != InvalidFunc and appChFid != InvalidFunc:
      let slot = p.f.newSlot(16, 8)
      let dst = p.f.emitStackAddr(slot, 0'i32)
      let r = p.f.emitCall(rawFid, [p.f.emitIConst(itI64, 1)], [itI64, itI64])
      p.f.emitStore(r[0], dst, 0'i32)
      p.f.emitStore(r[1], dst, 8'i32)
      discard p.f.emitCall(appChFid, [dst, ch], [])
      return pairRep(p.f.emitLoad(itI64, dst, 0'i32), p.f.emitLoad(itI64, dst, 8'i32), true, resT, resL)
    return p.zeroVal(resT)
  of mBoolToStr:
    let (_, fid) = getCompilerProcFunc(p.g, "nimBoolToStr", p.idgen)
    let b = p.toBoolI8(p.toScalar(p.genExpr(n[1]), itI8, false))
    if fid != InvalidFunc:
      let r = p.f.emitCall(fid, [b], [itI64, itI64])
      return pairRep(r[0], r[1], true, resT, resL)
    let trueDataId = p.g.getNimStringData("true")
    let falseDataId = p.g.getNimStringData("false")
    let tAddr = p.f.emitDataAddr(trueDataId)
    let fAddr = p.f.emitDataAddr(falseDataId)
    let selAddr = p.f.emitSelect(b, tAddr, fAddr)
    return pairRep(p.f.emitLoad(itI64, selAddr, 0'i32), p.f.emitLoad(itI64, selAddr, 8'i32), true, resT, resL)
  of mEnumToStr:
    let ev = p.toScalar(p.genExpr(n[1]), itI64, true)
    let et = n[1].typ.skipTypes(abstractVarRange)
    if et.kind == tyEnum and et.n != nil:
      let slot = p.f.newSlot(16, 8)
      let dst = p.f.emitStackAddr(slot, 0'i32)
      let defBlk = p.f.newBlock()
      let doneBlk = p.f.newBlock()
      var cases: seq[(uint64, ClifBlock)] = @[]
      var caseSyms: seq[tuple[blk: ClifBlock, name: string]] = @[]
      for field in et.n:
        if field.kind == nkSym:
          let cb = p.f.newBlock()
          let ename = if field.sym.ast != nil and field.sym.ast.kind in nkStrKinds:
            field.sym.ast.strVal else: field.sym.name.s
          cases.add (cast[uint64](int64(field.sym.position)), cb)
          caseSyms.add (cb, ename)
      p.f.emitSwitch(ev, defBlk, cases)
      for cs in caseSyms:
        p.f.switchToBlock(cs.blk)
        let d = p.g.getNimStringData(cs.name)
        let da = p.f.emitDataAddr(d)
        p.f.emitMemCpy(dst, da, 16'u32)
        p.f.emitJump(doneBlk)
      p.f.switchToBlock(defBlk)
      let emptyD = p.g.getNimStringData("")
      p.f.emitMemCpy(dst, p.f.emitDataAddr(emptyD), 16'u32)
      p.f.emitJump(doneBlk)
      p.f.switchToBlock(doneBlk)
      return pairRep(p.f.emitLoad(itI64, dst, 0'i32), p.f.emitLoad(itI64, dst, 8'i32), true, resT, resL)
    return p.zeroVal(resT)
  of mEcho:
    # Lower `echo(a, b, ...)` via `echoBinSafe` if available, else direct fwrite+putchar!
    var strArgs: seq[PNode] = @[]
    for i in 1 ..< n.len:
      var a = n[i]
      if a.kind == nkHiddenStdConv and a.len == 2: a = a[1]
      if a.kind == nkBracket:
        for ch in a: strArgs.add ch
      else:
        strArgs.add a
    let (_, echoFid) = getCompilerProcFunc(p.g, "echoBinSafe", p.idgen)
    if echoFid != InvalidFunc:
      let cnt = strArgs.len
      if cnt == 0:
        discard p.f.emitCall(echoFid, [p.f.emitIConst(itI64, 0), p.f.emitIConst(itI64, 0)], [])
      else:
        let slot = p.f.newSlot(cnt * 16, 8)
        let baseAddr = p.f.emitStackAddr(slot, 0'i32)
        for i, sa in strArgs:
          let (s0, s1, _) = p.toPair(p.genExpr(sa), classifyType(p.g.config, sa.typ))
          p.f.emitStore(s0, baseAddr, int32(i * 16))
          p.f.emitStore(s1, baseAddr, int32(i * 16 + 8))
        discard p.f.emitCall(echoFid, [baseAddr, p.f.emitIConst(itI64, int64(cnt))], [])
    else:
      # Fallback directly using POSIX `write(1, ptr, len)` so echo works even without syncio
      let writeFid = p.g.getLibcFunc("write", [itI32, itI64, itI64], [itI64])
      let fd1 = p.f.emitIConst(itI32, 1)
      for sa in strArgs:
        let (s0, s1, _) = p.toPair(p.genExpr(sa), classifyType(p.g.config, sa.typ))
        let hasLen = p.f.emitICmp(iccSgt, s0, p.f.emitIConst(itI64, 0))
        let wBlk = p.f.newBlock()
        let nextBlk = p.f.newBlock()
        p.f.emitBrIf(hasLen, wBlk, nextBlk)
        p.f.switchToBlock(wBlk)
        let dataPtr = p.f.emitBinOp(opIAdd, s1, p.f.emitIConst(itI64, 8))
        discard p.f.emitCall(writeFid, [fd1, dataPtr, s0], [itI64])
        p.f.emitJump(nextBlk)
        p.f.switchToBlock(nextBlk)
      let nlData = p.g.getCStringData("\n")
      discard p.f.emitCall(writeFid, [fd1, p.f.emitDataAddr(nlData), p.f.emitIConst(itI64, 1)], [itI64])
    return voidRep()
  of mExit:
    let code = if n.len >= 2: p.toScalar(p.genExpr(n[1]), itI32, true) else: p.f.emitIConst(itI32, 0)
    let exitFid = p.g.getLibcFunc("exit", [itI32], [])
    discard p.f.emitCall(exitFid, [code], [])
    p.f.emitTrap(tcUnreachable)
    return voidRep()
  of mGetTypeInfoV2:
    let t = n[1].typ.skipTypes({tyTypeDesc})
    let dataId = genTypeInfoV2Data(p.g, t, n.info, p.idgen)
    let v = if dataId != InvalidData: p.f.emitDataAddr(dataId) else: p.f.emitIConst(itI64, 0)
    return scalarRep(v, resT, resL)
  of mAccessTypeField:
    let baseT = n[1].typ.skipTypes(abstractInst)
    let objAddr =
      if baseT.kind in {tyVar, tyLent}:
        if n[1].kind == nkSym and n[1].sym.id in p.locals and p.locals[n[1].sym.id].kind == lkPtr:
          p.f.emitVarGet(p.locals[n[1].sym.id].varId)
        else:
          p.toScalar(p.genExpr(n[1]), itI64, false)
      elif baseT.kind in {tyRef, tyPtr}: p.toScalar(p.genExpr(n[1]), itI64, false)
      else: p.genAddr(n[1])
    return scalarRep(p.f.emitLoad(itI64, objAddr, 0'i32), resT, resL)
  of mAccessEnv:
    let vr = p.genExpr(n[1])
    let (_, v1, hasV1) = p.toPair(vr, classifyType(p.g.config, n[1].typ))
    return scalarRep(if hasV1: v1 else: p.f.emitIConst(itI64, 0), resT, resL)
  of mOf:
    let xNode = n[1]
    let targetT = n[2].typ.skipTypes({tyTypeDesc} + abstractPtrs + abstractInst)
    let xT = xNode.typ.skipTypes(abstractInst)
    let isRef = xT.kind in {tyRef, tyPtr}
    let objAddr = if isRef: p.toScalar(p.genExpr(xNode), itI64, false) else: p.genAddr(xNode)
    let depth = getObjDepth(targetT)
    let token = genDisplayElem(MD5Digest(hashType(targetT, p.g.config)))
    let (_, checkFid) = getCompilerProcFunc(p.g, "isObjDisplayCheck", p.idgen)
    if checkFid == InvalidFunc or depth < 0:
      return scalarRep(p.f.emitIConst(itI8, 0), resT, resL)
    if isRef:
      let resVar = p.f.newVar(itI8)
      let isNilP = p.f.emitICmp(iccEq, objAddr, p.f.emitIConst(itI64, 0))
      let nilBlk = p.f.newBlock()
      let okBlk = p.f.newBlock()
      let doneBlk = p.f.newBlock()
      p.f.emitBrIf(isNilP, nilBlk, okBlk)
      p.f.switchToBlock(nilBlk)
      p.f.emitVarSet(resVar, p.f.emitIConst(itI8, 0))
      p.f.emitJump(doneBlk)
      p.f.switchToBlock(okBlk)
      let mtype = p.f.emitLoad(itI64, objAddr, 0'i32)
      let ok = p.f.emitCall(checkFid, [mtype, p.f.emitIConst(itI16, int64(depth)),
                                       p.f.emitIConst(itI32, int64(token))], [itI8])[0]
      p.f.emitVarSet(resVar, ok)
      p.f.emitJump(doneBlk)
      p.f.switchToBlock(doneBlk)
      return scalarRep(p.f.emitVarGet(resVar), resT, resL)
    else:
      let mtype = p.f.emitLoad(itI64, objAddr, 0'i32)
      let ok = p.f.emitCall(checkFid, [mtype, p.f.emitIConst(itI16, int64(depth)),
                                       p.f.emitIConst(itI32, int64(token))], [itI8])[0]
      return scalarRep(ok, resT, resL)
  of mIncl, mExcl:
    let setNode = n[1]
    let sl = classifyType(p.g.config, setNode.typ)
    if sl.isSetScalar:
      let cur = p.toScalar(p.genExpr(setNode), sl.scalarTy, false)
      let mask = p.genSetScalarMask(setNode.typ, n[2], sl.scalarTy)
      let updated =
        if m == mIncl: p.f.emitBinOp(opBOr, cur, mask)
        else: p.f.emitBinOp(opBAnd, cur, p.f.emitUnOp(opBNot, mask))
      p.assignToNode(setNode, scalarRep(updated, setNode.typ, sl))
    else:
      let setAddr = p.genAddr(setNode)
      let first = p.setFirstOrd(setNode.typ)
      var ev = p.toScalar(p.genExpr(n[2]), itI64, false)
      if first != 0: ev = p.f.emitBinOp(opISub, ev, p.f.emitIConst(itI64, first))
      let byteIdx = p.f.emitBinOp(opUShr, ev, p.f.emitIConst(itI64, 3))
      let bitIdx = p.f.emitIntCast(p.f.emitBinOp(opBAnd, ev, p.f.emitIConst(itI64, 7)), itI8, false)
      let bitMask = p.f.emitBinOp(opIShl, p.f.emitIConst(itI8, 1), bitIdx)
      let byteAddr = p.f.emitBinOp(opIAdd, setAddr, byteIdx)
      let curByte = p.f.emitLoad(itI8, byteAddr, 0'i32)
      let newByte =
        if m == mIncl: p.f.emitBinOp(opBOr, curByte, bitMask)
        else: p.f.emitBinOp(opBAnd, curByte, p.f.emitUnOp(opBNot, bitMask))
      p.f.emitStore(newByte, byteAddr, 0'i32)
    return voidRep()
  of mInSet:
    let setNode = n[1]
    let sl = classifyType(p.g.config, setNode.typ)
    if sl.isSetScalar:
      let cur = p.toScalar(p.genExpr(setNode), sl.scalarTy, false)
      let mask = p.genSetScalarMask(setNode.typ, n[2], sl.scalarTy)
      let masked = p.f.emitBinOp(opBAnd, cur, mask)
      return scalarRep(p.f.emitICmp(iccNe, masked, p.f.emitIConst(sl.scalarTy, 0)), resT, resL)
    else:
      let setAddr = p.toAddr(p.genExpr(setNode), sl)
      let first = p.setFirstOrd(setNode.typ)
      var ev = p.toScalar(p.genExpr(n[2]), itI64, false)
      if first != 0: ev = p.f.emitBinOp(opISub, ev, p.f.emitIConst(itI64, first))
      let byteIdx = p.f.emitBinOp(opUShr, ev, p.f.emitIConst(itI64, 3))
      let bitIdx = p.f.emitIntCast(p.f.emitBinOp(opBAnd, ev, p.f.emitIConst(itI64, 7)), itI8, false)
      let bitMask = p.f.emitBinOp(opIShl, p.f.emitIConst(itI8, 1), bitIdx)
      let byteVal = p.f.emitLoad(itI8, p.f.emitBinOp(opIAdd, setAddr, byteIdx), 0'i32)
      let masked = p.f.emitBinOp(opBAnd, byteVal, bitMask)
      return scalarRep(p.f.emitICmp(iccNe, masked, p.f.emitIConst(itI8, 0)), resT, resL)
  of mCard:
    let setNode = n[1]
    let sl = classifyType(p.g.config, setNode.typ)
    if sl.isSetScalar:
      let cur = p.toScalar(p.genExpr(setNode), sl.scalarTy, false)
      let cnt = p.f.emitBitOp(boPopcnt, cur)
      return scalarRep(p.coerceInt(cnt, resL.scalarTy, false), resT, resL)
    else:
      let setAddr = p.toAddr(p.genExpr(setNode), sl)
      var acc = p.f.emitIConst(itI64, 0)
      for i in 0 ..< sl.size:
        let b = p.f.emitLoad(itI8, setAddr, int32(i))
        let bc = p.f.emitIntCast(p.f.emitBitOp(boPopcnt, b), itI64, false)
        acc = p.f.emitBinOp(opIAdd, acc, bc)
      return scalarRep(p.coerceInt(acc, resL.scalarTy, false), resT, resL)
  of mPlusSet, mMinusSet, mMulSet, mXorSet:
    if resL.isSetScalar:
      let a = p.toScalar(p.genExpr(n[1]), resL.scalarTy, false)
      let b = p.toScalar(p.genExpr(n[2]), resL.scalarTy, false)
      let r = case m
        of mPlusSet: p.f.emitBinOp(opBOr, a, b)
        of mMulSet: p.f.emitBinOp(opBAnd, a, b)
        of mXorSet: p.f.emitBinOp(opBXor, a, b)
        else: p.f.emitBinOp(opBAnd, a, p.f.emitUnOp(opBNot, b))
      return scalarRep(r, resT, resL)
    else:
      let aAddr = p.toAddr(p.genExpr(n[1]), resL)
      let bAddr = p.toAddr(p.genExpr(n[2]), resL)
      let slot = p.f.newSlot(resL.size, max(1, resL.align))
      let dAddr = p.f.emitStackAddr(slot, 0'i32)
      for i in 0 ..< resL.size:
        let ba = p.f.emitLoad(itI8, aAddr, int32(i))
        let bb = p.f.emitLoad(itI8, bAddr, int32(i))
        let br = case m
          of mPlusSet: p.f.emitBinOp(opBOr, ba, bb)
          of mMulSet: p.f.emitBinOp(opBAnd, ba, bb)
          of mXorSet: p.f.emitBinOp(opBXor, ba, bb)
          else: p.f.emitBinOp(opBAnd, ba, p.f.emitUnOp(opBNot, bb))
        p.f.emitStore(br, dAddr, int32(i))
      return memRep(dAddr, resL.size, resT, resL)
  of mEqSet, mLeSet, mLtSet:
    let sl = classifyType(p.g.config, n[1].typ)
    if sl.isSetScalar:
      let a = p.toScalar(p.genExpr(n[1]), sl.scalarTy, false)
      let b = p.toScalar(p.genExpr(n[2]), sl.scalarTy, false)
      case m
      of mEqSet:
        return scalarRep(p.f.emitICmp(iccEq, a, b), resT, resL)
      of mLeSet:
        let diff = p.f.emitBinOp(opBAnd, a, p.f.emitUnOp(opBNot, b))
        return scalarRep(p.f.emitICmp(iccEq, diff, p.f.emitIConst(sl.scalarTy, 0)), resT, resL)
      else:
        let diff = p.f.emitBinOp(opBAnd, a, p.f.emitUnOp(opBNot, b))
        let sub = p.f.emitICmp(iccEq, diff, p.f.emitIConst(sl.scalarTy, 0))
        let neq = p.f.emitICmp(iccNe, a, b)
        return scalarRep(p.f.emitBinOp(opBAnd, sub, neq), resT, resL)
    else:
      let aAddr = p.toAddr(p.genExpr(n[1]), sl)
      let bAddr = p.toAddr(p.genExpr(n[2]), sl)
      if m == mEqSet:
        let cmp = p.f.emitCall(p.g.getLibcFunc("memcmp", [itI64, itI64, itI64], [itI32]),
                               [aAddr, bAddr, p.f.emitIConst(itI64, int64(sl.size))], [itI32])[0]
        return scalarRep(p.f.emitICmp(iccEq, cmp, p.f.emitIConst(itI32, 0)), resT, resL)
      else:
        var isSub = p.f.emitIConst(itI8, 1)
        var anyDiff = p.f.emitIConst(itI8, 0)
        for i in 0 ..< sl.size:
          let ba = p.f.emitLoad(itI8, aAddr, int32(i))
          let bb = p.f.emitLoad(itI8, bAddr, int32(i))
          let bad = p.f.emitBinOp(opBAnd, ba, p.f.emitUnOp(opBNot, bb))
          isSub = p.f.emitBinOp(opBAnd, isSub, p.f.emitICmp(iccEq, bad, p.f.emitIConst(itI8, 0)))
          anyDiff = p.f.emitBinOp(opBOr, anyDiff, p.f.emitICmp(iccNe, ba, bb))
        let r = if m == mLtSet: p.f.emitBinOp(opBAnd, isSub, anyDiff) else: isSub
        return scalarRep(r, resT, resL)
  of mArrToSeq:
    let arrNode = n[1]
    let arrT = arrNode.typ.skipTypes(abstractVarRange)
    let cnt = toInt64(lengthOrd(p.g.config, arrT.indexType))
    let elemT = arrT.elementType
    let el = classifyType(p.g.config, elemT)
    let (_, payFid) = getCompilerProcFunc(p.g, "newSeqPayload", p.idgen)
    let payPtr =
      if payFid != InvalidFunc and cnt > 0:
        p.f.emitCall(payFid, [p.f.emitIConst(itI64, cnt),
                              p.f.emitIConst(itI64, int64(max(1, el.size))),
                              p.f.emitIConst(itI64, int64(max(1, el.align)))], [itI64])[0]
      else:
        p.f.emitIConst(itI64, 0)
    if cnt > 0:
      let srcAddr = p.toAddr(p.genExpr(arrNode), classifyType(p.g.config, arrT))
      let dstData = p.f.emitBinOp(opIAdd, payPtr, p.f.emitIConst(itI64, int64(seqDataOffset(p.g.config, elemT))))
      p.f.emitMemCpy(dstData, srcAddr, uint32(cnt.int * max(1, el.size)))
    return pairRep(p.f.emitIConst(itI64, cnt), payPtr, true, resT, resL)
  of mNewSeqOfCap:
    let seqT = resT.skipTypes(abstractVarRange)
    let elemT = seqT.elementType
    let el = classifyType(p.g.config, elemT)
    let capV = p.toScalar(p.genExpr(n[1]), itI64, true)
    let (_, payFid) = getCompilerProcFunc(p.g, "newSeqPayloadUninit", p.idgen)
    let payPtr =
      if payFid != InvalidFunc:
        p.f.emitCall(payFid, [capV,
                              p.f.emitIConst(itI64, int64(max(1, el.size))),
                              p.f.emitIConst(itI64, int64(max(1, el.align)))], [itI64])[0]
      else:
        p.f.emitIConst(itI64, 0)
    return pairRep(p.f.emitIConst(itI64, 0), payPtr, true, resT, resL)
  of mDestroy:
    var arg = n[1]
    if arg.kind in {nkAddr, nkHiddenAddr}: arg = arg[0]
    let t = arg.typ.skipTypes(abstractVar + abstractInst + {tyRange, tyOwned, tySink})
    case t.kind
    of tyString:
      let argAddr = p.genAddr(arg)
      if p.g.config.usesSso():
        let (_, fid) = getCompilerProcFunc(p.g, "nimDestroyStrV1", p.idgen)
        if fid != InvalidFunc:
          let v0 = p.f.emitLoad(itI64, argAddr, 0'i32)
          let v1 = p.f.emitLoad(itI64, argAddr, 8'i32)
          discard p.f.emitCall(fid, [v0, v1], [])
      else:
        let rp = p.f.emitLoad(itI64, argAddr, 8'i32)
        let notNil = p.f.emitICmp(iccNe, rp, p.f.emitIConst(itI64, 0))
        let chkCapBlk = p.f.newBlock()
        let freeBlk = p.f.newBlock()
        let doneBlk = p.f.newBlock()
        p.f.emitBrIf(notNil, chkCapBlk, doneBlk)
        p.f.switchToBlock(chkCapBlk)
        let cap = p.f.emitLoad(itI64, rp, 0'i32)
        let isLit = p.f.emitBinOp(opBAnd, cap, p.f.emitIConst(itI64, NimStrLitFlag))
        let notLit = p.f.emitICmp(iccEq, isLit, p.f.emitIConst(itI64, 0))
        p.f.emitBrIf(notLit, freeBlk, doneBlk)
        p.f.switchToBlock(freeBlk)
        let fnName = if optThreads in p.g.config.globalOptions: "deallocShared" else: "dealloc"
        let (_, deallocFid) = getCompilerProcFunc(p.g, fnName, p.idgen)
        if deallocFid != InvalidFunc:
          discard p.f.emitCall(deallocFid, [rp], [])
        if not p.f.isTerminated: p.f.emitJump(doneBlk)
        p.f.switchToBlock(doneBlk)
    of tySequence:
      let argAddr = p.genAddr(arg)
      let rp = p.f.emitLoad(itI64, argAddr, 8'i32)
      let el = classifyType(p.g.config, t.elementType)
      let notNil = p.f.emitICmp(iccNe, rp, p.f.emitIConst(itI64, 0))
      let chkCapBlk = p.f.newBlock()
      let freeBlk = p.f.newBlock()
      let doneBlk = p.f.newBlock()
      p.f.emitBrIf(notNil, chkCapBlk, doneBlk)
      p.f.switchToBlock(chkCapBlk)
      let cap = p.f.emitLoad(itI64, rp, 0'i32)
      let isLit = p.f.emitBinOp(opBAnd, cap, p.f.emitIConst(itI64, NimStrLitFlag))
      let notLit = p.f.emitICmp(iccEq, isLit, p.f.emitIConst(itI64, 0))
      p.f.emitBrIf(notLit, freeBlk, doneBlk)
      p.f.switchToBlock(freeBlk)
      let (_, deallocFid) = getCompilerProcFunc(p.g, "alignedDealloc", p.idgen)
      if deallocFid != InvalidFunc:
        discard p.f.emitCall(deallocFid, [rp, p.f.emitIConst(itI64, int64(max(1, el.align)))], [])
      if not p.f.isTerminated: p.f.emitJump(doneBlk)
      p.f.switchToBlock(doneBlk)
    else:
      discard
    return voidRep()
  of mNewSeq, mSetLengthSeq, mSetLengthSeqUninit, mAppendSeqElem,
     mOpenArrayToSeq, mFinished, mDup, mTrace, mGCref, mGCunref,
     mParseBiggestFloat:
    # Under `--mm:orc`, these magics normally have real Nim proc bodies in `system`/`seqs_v2`.
    if n[0].kind == nkSym:
      let s = n[0].sym
      let body = safeGetBody(p.g.graph, s)
      if (body != nil and body.kind != nkEmpty) or sfImportc in s.flags:
        return p.genNormalCall(n)
    return p.zeroVal(resT)
  of mArrGet:
    var br = newNodeIT(nkBracketExpr, n.info, n.typ)
    br.add n[1]
    br.add n[2]
    return p.genExpr(br)
  of mArrPut:
    var br = newNodeIT(nkBracketExpr, n.info, n[3].typ)
    br.add n[1]
    br.add n[2]
    let v = p.genExpr(n[3])
    p.assignToNode(br, v)
    return voidRep()
  of mAsgn:
    var lhs = n[1]
    let wasAddr = lhs.kind in {nkAddr, nkHiddenAddr}
    if wasAddr: lhs = lhs[0]
    if not wasAddr and lhs.typ != nil and lhs.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}:
      if not (lhs.kind == nkSym and lhs.sym.id in p.locals and p.locals[lhs.sym.id].kind == lkPtr):
        let deref = newNodeIT(nkHiddenDeref, lhs.info, lhs.typ.skipTypes(abstractInst).elementType)
        deref.add lhs
        lhs = deref
    let v = p.genExpr(n[2])
    p.assignToNode(lhs, v)
    return voidRep()
  of mSlice:
    let (dPtr, dLen) = p.genOpenArrayPair(n)
    return pairRep(dPtr, dLen, true, resT, resL)
  of mProcCall:
    var sub = copyNode(n)
    for i in 1 ..< n.len: sub.add n[i]
    return p.genNormalCall(sub)
  else:
    # If the magic symbol actually has a body (e.g. generatedMagics), call it normally
    if n[0].kind == nkSym and safeGetBody(p.g.graph, n[0].sym) != nil and
       safeGetBody(p.g.graph, n[0].sym).kind != nkEmpty:
      return p.genNormalCall(n)
    return p.zeroVal(resT)

# --- Expression lowering ---

proc genExpr(p: ProcCtx; n: PNode): ValRep =
  if n == nil: return voidRep()
  let t = n.typ
  let l = classifyType(p.g.config, t)

  case n.kind
  of nkEmpty, nkCommentStmt, nkType, nkPragma:
    return voidRep()
  of nkCharLit..nkUInt64Lit:
    if l.kind == akVoid: return voidRep()
    let ty = if l.kind == akScalar: l.scalarTy else: itI64
    return scalarRep(p.f.emitIConst(ty, n.intVal), t, l)
  of nkFloatLit..nkFloat128Lit:
    if l.scalarTy == itF32:
      return scalarRep(p.f.emitF32Const(float32(n.floatVal)), t, l)
    else:
      return scalarRep(p.f.emitF64Const(float64(n.floatVal)), t, l)
  of nkNilLit:
    return p.zeroVal(t)
  of nkStrLit..nkTripleStrLit:
    let baseT = if t != nil: t.skipTypes(abstractVarRange) else: nil
    if baseT != nil and baseT.kind == tyCstring:
      let cid = p.g.getCStringData(n.strVal)
      return scalarRep(p.f.emitDataAddr(cid), t, l)
    else:
      let sid = p.g.getNimStringData(n.strVal)
      let address = p.f.emitDataAddr(sid)
      let v0 = p.f.emitLoad(itI64, address, 0'i32)
      let v1 = p.f.emitLoad(itI64, address, 8'i32)
      return pairRep(v0, v1, true, t, l)
  of nkSym:
    let s = n.sym
    if s.kind == skEnumField:
      let ty = if l.kind == akScalar: l.scalarTy else: itI64
      return scalarRep(p.f.emitIConst(ty, int64(s.position)), t, l)
    if s.kind == skConst:
      if s.astdef != nil and s.astdef.kind != nkEmpty:
        return p.genExpr(s.astdef)
      return p.zeroVal(t)
    if s.kind in routineKinds:
      let fid = declareOrQueueProc(p.g, s, p.idgen)
      let faddr = p.f.emitFuncAddr(fid)
      if l.isClosure:
        return pairRep(faddr, p.f.emitIConst(itI64, 0), true, t, l)
      return scalarRep(faddr, t, l)
    if s.id in p.locals:
      let loc = p.locals[s.id]
      case loc.kind
      of lkVar:
        return scalarRep(p.f.emitVarGet(loc.varId), t, loc.layout)
      of lkSlot:
        let address = p.f.emitStackAddr(loc.slotId, 0'i32)
        if loc.layout.kind == akScalar:
          return scalarRep(p.f.emitLoad(loc.layout.scalarTy, address, 0'i32), t, loc.layout)
        elif loc.layout.kind == akRegPair:
          let (v0, v1, hasV1) = p.toPair(memRep(address, loc.layout.size, t, loc.layout), loc.layout)
          return pairRep(v0, v1, hasV1, t, loc.layout)
        else:
          return memRep(address, loc.layout.size, t, loc.layout)
      of lkPtr:
        let address = p.f.emitVarGet(loc.varId)
        let symBase = s.typ.skipTypes(abstractInst)
        if symBase.kind in {tyVar, tyLent}:
          # `transf` folds `addr x` (where `x: var T`) into a bare `nkSym(x)` with `n.typ == ptr T`,
          # and passes `var` params through as bare `nkSym(x)` with `n.typ == var T`.
          let nodeBase = if t != nil: t.skipTypes(abstractInst) else: nil
          let elemBase = symBase.elementType.skipTypes(abstractInst)
          let isAddrOfVar =
            (nodeBase != nil and nodeBase.kind in {tyVar, tyLent}) or
            (nodeBase != nil and nodeBase.kind in {tyPtr, tyPointer} and
             (elemBase.kind notin {tyPtr, tyPointer} or
              (nodeBase.kind == tyPtr and nodeBase.elementType.skipTypes(abstractInst).kind in {tyPtr, tyPointer})))
          if isAddrOfVar:
            return scalarRep(address, t, classifyType(p.g.config, t))
          let derefL = classifyType(p.g.config, symBase.elementType)
          if derefL.kind == akScalar:
            return scalarRep(p.f.emitLoad(derefL.scalarTy, address, 0'i32), symBase.elementType, derefL)
          elif derefL.kind == akRegPair:
            let (v0, v1, hasV1) = p.toPair(memRep(address, derefL.size, symBase.elementType, derefL), derefL)
            return pairRep(v0, v1, hasV1, symBase.elementType, derefL)
          else:
            return memRep(address, derefL.size, symBase.elementType, derefL)
        else:
          return memRep(address, loc.layout.size, t, loc.layout)
      of lkOpenArray:
        return pairRep(p.f.emitVarGet(loc.varId), p.f.emitVarGet(loc.lenVarId), true, t, loc.layout)
    # Global variable / let / importc variable
    if sfImportc in s.flags and needsCShimVar(p.g.config, s):
      let fid = p.g.getShimVarGetter(s)
      let retTy = if l.kind == akScalar: l.scalarTy else: itI64
      let v = p.f.emitCall(fid, [], [retTy])[0]
      if l.kind == akScalar:
        return scalarRep(v, t, l)
      else:
        return memRep(v, l.size, t, l)
    let did = p.g.ensureGlobal(s, p.idgen)
    let gaddr = p.f.emitDataAddr(did)
    if l.kind == akScalar:
      return scalarRep(p.f.emitLoad(l.scalarTy, gaddr, 0'i32), t, l)
    elif l.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(memRep(gaddr, l.size, t, l), l)
      return pairRep(v0, v1, hasV1, t, l)
    else:
      return memRep(gaddr, l.size, t, l)
  of nkAddr, nkHiddenAddr:
    return scalarRep(p.genAddr(n[0]), t, l)
  of nkDerefExpr, nkHiddenDeref:
    let address = p.genAddr(n)
    if l.kind == akVoid: return voidRep()
    if l.kind == akScalar:
      return scalarRep(p.f.emitLoad(l.scalarTy, address, 0'i32), t, l)
    elif l.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(memRep(address, l.size, t, l), l)
      return pairRep(v0, v1, hasV1, t, l)
    else:
      return memRep(address, l.size, t, l)
  of nkDotExpr, nkCheckedFieldExpr, nkBracketExpr:
    let address = p.genAddr(n)
    if l.kind == akVoid: return voidRep()
    if l.kind == akScalar:
      return scalarRep(p.f.emitLoad(l.scalarTy, address, 0'i32), t, l)
    elif l.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(memRep(address, l.size, t, l), l)
      return pairRep(v0, v1, hasV1, t, l)
    else:
      return memRep(address, l.size, t, l)
  of nkObjConstr:
    let baseT = t.skipTypes(abstractInst + {tyOwned})
    let isRef = baseT.kind == tyRef
    let objT = if isRef: baseT.elementType.skipTypes(abstractInst) else: baseT
    let ol = classifyType(p.g.config, objT)
    var objAddr: ClifVal
    if isRef:
      let (_, newObjFid) = getCompilerProcFunc(p.g, "nimNewObj", p.idgen)
      if newObjFid != InvalidFunc:
        objAddr = p.f.emitCall(newObjFid, [p.f.emitIConst(itI64, int64(max(1, ol.size))),
                                           p.f.emitIConst(itI64, int64(max(1, ol.align)))], [itI64])[0]
      else:
        objAddr = p.f.emitCall(p.g.getLibcFunc("calloc", [itI64, itI64], [itI64]),
                               [p.f.emitIConst(itI64, 1), p.f.emitIConst(itI64, int64(max(1, ol.size)))], [itI64])[0]
    else:
      let slot = p.f.newSlot(max(1, ol.size), max(1, ol.align))
      objAddr = p.f.emitStackAddr(slot, 0'i32)
      let zb = p.f.emitIConst(itI8, 0)
      p.f.emitMemSet(objAddr, zb, uint32(max(1, ol.size)))
    if ol.hasMType:
      let rtti = genTypeInfoV2Data(p.g, objT, n.info, p.idgen)
      if rtti != InvalidData:
        p.f.emitStore(p.f.emitDataAddr(rtti), objAddr, 0'i32)
    for i in 1 ..< n.len:
      let item = n[i]
      if item.kind == nkExprColonExpr and item.len == 2 and item[0].kind == nkSym:
        let fSym = item[0].sym
        let fOff = getFieldOffset(p.g.config, objT, fSym)
        let fVal = p.genExpr(item[1])
        let fl = classifyType(p.g.config, fSym.typ)
        let fAddr = if fOff == 0: objAddr
                    else: p.f.emitBinOp(opIAdd, objAddr, p.f.emitIConst(itI64, int64(fOff)))
        p.storeVal(fAddr, fVal, fl)
    if isRef:
      return scalarRep(objAddr, t, l)
    elif l.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(memRep(objAddr, ol.size, t, ol), l)
      return pairRep(v0, v1, hasV1, t, l)
    else:
      return memRep(objAddr, ol.size, t, ol)
  of nkTupleConstr, nkPar:
    if t != nil and t.skipTypes(abstractInst).kind == tyProc and n.len == 2:
      let fnVal = p.toScalar(p.genExpr(n[0]), itI64, false)
      let envVal = if n[1].kind != nkNilLit: p.toScalar(p.genExpr(n[1]), itI64, false)
                   else: p.f.emitIConst(itI64, 0)
      return pairRep(fnVal, envVal, true, t, l)
    if n.kind == nkPar and n.len == 1 and (t == nil or t.skipTypes(abstractInst).kind != tyTuple):
      return p.genExpr(n[0])
    let slot = p.f.newSlot(max(1, l.size), max(1, l.align))
    let baseAddr = p.f.emitStackAddr(slot, 0'i32)
    let zb = p.f.emitIConst(itI8, 0)
    p.f.emitMemSet(baseAddr, zb, uint32(max(1, l.size)))
    let tupT = t.skipTypes(abstractInst)
    for i in 0 ..< n.len:
      let item = if n[i].kind == nkExprColonExpr: n[i][1] else: n[i]
      let fOff = getTupleFieldOffset(p.g.config, tupT, i)
      let fT = if i < tupT.kidsLen: tupT[i] else: item.typ
      let fl = classifyType(p.g.config, fT)
      let fv = p.genExpr(item)
      let fAddr = if fOff == 0: baseAddr
                  else: p.f.emitBinOp(opIAdd, baseAddr, p.f.emitIConst(itI64, int64(fOff)))
      p.storeVal(fAddr, fv, fl)
    if l.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(memRep(baseAddr, l.size, t, l), l)
      return pairRep(v0, v1, hasV1, t, l)
    return memRep(baseAddr, l.size, t, l)
  of nkBracket:
    let baseT = t.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
    if baseT.kind == tySequence:
      let elemT = baseT.elementType
      let el = classifyType(p.g.config, elemT)
      let cnt = n.len
      if cnt == 0:
        return pairRep(p.f.emitIConst(itI64, 0), p.f.emitIConst(itI64, 0), true, t, l)
      let (_, payFid) = getCompilerProcFunc(p.g, "newSeqPayload", p.idgen)
      let payPtr =
        if payFid != InvalidFunc:
          p.f.emitCall(payFid, [p.f.emitIConst(itI64, int64(cnt)),
                                p.f.emitIConst(itI64, int64(max(1, el.size))),
                                p.f.emitIConst(itI64, int64(max(1, el.align)))], [itI64])[0]
        else:
          p.f.emitIConst(itI64, 0)
      let dataStart = p.f.emitBinOp(opIAdd, payPtr, p.f.emitIConst(itI64, int64(seqDataOffset(p.g.config, elemT))))
      for i in 0 ..< cnt:
        let ev = p.genExpr(n[i])
        let dst = if i == 0: dataStart
                  else: p.f.emitBinOp(opIAdd, dataStart, p.f.emitIConst(itI64, int64(i * max(1, el.size))))
        p.storeVal(dst, ev, el)
      return pairRep(p.f.emitIConst(itI64, int64(cnt)), payPtr, true, t, l)
    else:
      # tyArray literal (including nfBroadcast)
      let elemT = if baseT.kind == tyArray: baseT.elementType
                  elif n.len > 0: n[0].typ
                  else: getSysType(p.g.graph, n.info, tyInt)
      let el = classifyType(p.g.config, elemT)
      let elemSz = max(1, el.size)
      let totalCnt = if baseT.kind == tyArray: max(1, toInt64(lengthOrd(p.g.config, baseT.indexType)).int)
                     else: max(1, n.len)
      let slot = p.f.newSlot(max(1, totalCnt * elemSz), max(1, el.align))
      let baseAddr = p.f.emitStackAddr(slot, 0'i32)
      let zb = p.f.emitIConst(itI8, 0)
      p.f.emitMemSet(baseAddr, zb, uint32(max(1, totalCnt * elemSz)))
      if nfBroadcast notin n.flags:
        for i in 0 ..< min(n.len, totalCnt):
          let ev = p.genExpr(n[i])
          let dst = if i == 0: baseAddr
                    else: p.f.emitBinOp(opIAdd, baseAddr, p.f.emitIConst(itI64, int64(i * elemSz)))
          p.storeVal(dst, ev, el)
      return memRep(baseAddr, totalCnt * elemSz, t, l)
  of nkCurly:
    let first = p.setFirstOrd(t)
    if l.isSetScalar:
      var acc = p.f.emitIConst(l.scalarTy, 0)
      let one = p.f.emitIConst(l.scalarTy, 1)
      for item in n:
        if item.kind == nkRange:
          if item[0].kind in {nkCharLit..nkUInt64Lit} and item[1].kind in {nkCharLit..nkUInt64Lit}:
            var mask = 0'u64
            for v in item[0].intVal .. item[1].intVal:
              let bit = int(v - first)
              if bit >= 0 and bit < 64:
                mask = mask or (1'u64 shl bit)
            acc = p.f.emitBinOp(opBOr, acc, p.f.emitIConst(l.scalarTy, cast[int64](mask)))
          else:
            let lo = p.toScalar(p.genExpr(item[0]), itI64, true)
            let hi = p.toScalar(p.genExpr(item[1]), itI64, true)
            let idxV = p.f.newVar(itI64)
            let accV = p.f.newVar(l.scalarTy)
            p.f.emitVarSet(idxV, lo)
            p.f.emitVarSet(accV, acc)
            let hdr = p.f.newBlock()
            let bdy = p.f.newBlock()
            let ext = p.f.newBlock()
            p.f.emitJump(hdr)
            p.f.switchToBlock(hdr)
            let cur = p.f.emitVarGet(idxV)
            p.f.emitBrIf(p.f.emitICmp(iccSle, cur, hi), bdy, ext)
            p.f.switchToBlock(bdy)
            let sh = p.coerceInt(p.f.emitBinOp(opISub, cur, p.f.emitIConst(itI64, first)), l.scalarTy, false)
            p.f.emitVarSet(accV, p.f.emitBinOp(opBOr, p.f.emitVarGet(accV), p.f.emitBinOp(opIShl, one, sh)))
            p.f.emitVarSet(idxV, p.f.emitBinOp(opIAdd, cur, p.f.emitIConst(itI64, 1)))
            p.f.emitJump(hdr)
            p.f.switchToBlock(ext)
            acc = p.f.emitVarGet(accV)
        else:
          var ev = p.toScalar(p.genExpr(item), l.scalarTy, false)
          if first != 0: ev = p.f.emitBinOp(opISub, ev, p.f.emitIConst(l.scalarTy, first))
          acc = p.f.emitBinOp(opBOr, acc, p.f.emitBinOp(opIShl, one, ev))
      return scalarRep(acc, t, l)
    else:
      let slot = p.f.newSlot(max(1, l.size), max(1, l.align))
      let baseAddr = p.f.emitStackAddr(slot, 0'i32)
      p.f.emitMemSet(baseAddr, p.f.emitIConst(itI8, 0), uint32(max(1, l.size)))
      for item in n:
        if item.kind == nkRange:
          let lo = p.toScalar(p.genExpr(item[0]), itI64, true)
          let hi = p.toScalar(p.genExpr(item[1]), itI64, true)
          let idxV = p.f.newVar(itI64)
          p.f.emitVarSet(idxV, lo)
          let hdr = p.f.newBlock()
          let bdy = p.f.newBlock()
          let ext = p.f.newBlock()
          p.f.emitJump(hdr)
          p.f.switchToBlock(hdr)
          let cur = p.f.emitVarGet(idxV)
          p.f.emitBrIf(p.f.emitICmp(iccSle, cur, hi), bdy, ext)
          p.f.switchToBlock(bdy)
          let adj = if first != 0: p.f.emitBinOp(opISub, cur, p.f.emitIConst(itI64, first)) else: cur
          let bi = p.f.emitBinOp(opUShr, adj, p.f.emitIConst(itI64, 3))
          let bit = p.f.emitIntCast(p.f.emitBinOp(opBAnd, adj, p.f.emitIConst(itI64, 7)), itI8, false)
          let ba = p.f.emitBinOp(opIAdd, baseAddr, bi)
          let oldB = p.f.emitLoad(itI8, ba, 0'i32)
          p.f.emitStore(p.f.emitBinOp(opBOr, oldB, p.f.emitBinOp(opIShl, p.f.emitIConst(itI8, 1), bit)), ba, 0'i32)
          p.f.emitVarSet(idxV, p.f.emitBinOp(opIAdd, cur, p.f.emitIConst(itI64, 1)))
          p.f.emitJump(hdr)
          p.f.switchToBlock(ext)
        else:
          var ev = p.toScalar(p.genExpr(item), itI64, false)
          if first != 0: ev = p.f.emitBinOp(opISub, ev, p.f.emitIConst(itI64, first))
          let bi = p.f.emitBinOp(opUShr, ev, p.f.emitIConst(itI64, 3))
          let bit = p.f.emitIntCast(p.f.emitBinOp(opBAnd, ev, p.f.emitIConst(itI64, 7)), itI8, false)
          let ba = p.f.emitBinOp(opIAdd, baseAddr, bi)
          let oldB = p.f.emitLoad(itI8, ba, 0'i32)
          p.f.emitStore(p.f.emitBinOp(opBOr, oldB, p.f.emitBinOp(opIShl, p.f.emitIConst(itI8, 1), bit)), ba, 0'i32)
      return memRep(baseAddr, l.size, t, l)
  of nkClosure:
    let fnVal = p.toScalar(p.genExpr(n[0]), itI64, false)
    let envVal = if n.len >= 2 and n[1].kind != nkNilLit: p.toScalar(p.genExpr(n[1]), itI64, false)
                 else: p.f.emitIConst(itI64, 0)
    return pairRep(fnVal, envVal, true, t, l)
  of nkStringToCString:
    let (_, fid) = getCompilerProcFunc(p.g, "nimToCStringConv", p.idgen)
    let (s0, s1, _) = p.toPair(p.genExpr(n[0]), classifyType(p.g.config, n[0].typ))
    if fid != InvalidFunc:
      return scalarRep(p.f.emitCall(fid, [s0, s1], [itI64])[0], t, l)
    let emptyC = p.f.emitDataAddr(p.g.getCStringData(""))
    let isZ = p.f.emitICmp(iccEq, s0, p.f.emitIConst(itI64, 0))
    let dataP = p.f.emitBinOp(opIAdd, s1, p.f.emitIConst(itI64, 8))
    return scalarRep(p.f.emitSelect(isZ, emptyC, dataP), t, l)
  of nkCStringToString:
    let (_, fid) = getCompilerProcFunc(p.g, "cstrToNimstr", p.idgen)
    let cs = p.toScalar(p.genExpr(n[0]), itI64, false)
    if fid != InvalidFunc:
      let r = p.f.emitCall(fid, [cs], [itI64, itI64])
      return pairRep(r[0], r[1], true, t, l)
    return p.zeroVal(t)
  of nkObjUpConv, nkObjDownConv:
    let src = p.genExpr(n[0])
    if l.kind == akScalar:
      return scalarRep(p.toScalar(src, l.scalarTy, l.isSigned), t, l)
    return src
  of nkChckRange, nkChckRangeF, nkChckRange64:
    let src = p.genExpr(n[0])
    if l.kind == akScalar:
      let v = p.toScalar(src, l.scalarTy, l.isSigned)
      if optRangeCheck in p.options and n.len >= 3 and not p.inSystemNoExc and l.scalarTy.isIntIr:
        let lo = p.toScalar(p.genExpr(n[1]), l.scalarTy, l.isSigned)
        let hi = p.toScalar(p.genExpr(n[2]), l.scalarTy, l.isSigned)
        let ccLt = if l.isSigned: iccSlt else: iccUlt
        let ccGt = if l.isSigned: iccSgt else: iccUgt
        let bad = p.f.emitBinOp(opBOr, p.f.emitICmp(ccLt, v, lo), p.f.emitICmp(ccGt, v, hi))
        let errBlk = p.f.newBlock()
        let okBlk = p.f.newBlock()
        p.f.emitBrIf(bad, errBlk, okBlk)
        p.f.switchToBlock(errBlk)
        let (_, rFid) = getCompilerProcFunc(p.g, "raiseRangeErrorNoArgs", p.idgen)
        if rFid != InvalidFunc:
          discard p.f.emitCall(rFid, [], [])
          p.emitUnwindJump()
        else:
          p.f.emitTrap(tcBounds)
        p.f.switchToBlock(okBlk)
      return scalarRep(v, t, l)
    return src
  of nkHiddenStdConv, nkHiddenSubConv, nkConv:
    let srcNode = n[1]
    if l.isOpenArray:
      let (dPtr, dLen) = p.genOpenArrayPair(srcNode)
      return pairRep(dPtr, dLen, true, t, l)
    let srcBase = if srcNode.typ != nil: srcNode.typ.skipTypes(abstractInst) else: nil
    let dstBase = if t != nil: t.skipTypes(abstractInst) else: nil
    if srcBase != nil and srcBase.kind in {tyVar, tyLent} and dstBase != nil and
       dstBase.kind in {tyPtr, tyPointer, tyVar, tyLent, tyCstring}:
      return scalarRep(p.genAddr(srcNode), t, l)
    let srcL = classifyType(p.g.config, srcNode.typ)
    let srcVr = p.genExpr(srcNode)
    if l.kind == akVoid: return voidRep()
    if l.kind == akScalar:
      if srcL.isClosure:
        return scalarRep(p.toPair(srcVr, srcL).v0, t, l)
      let sv = p.toScalar(srcVr, itVoid, srcL.isSigned)
      return scalarRep(p.coerceInt(sv, l.scalarTy, srcL.isSigned), t, l)
    elif l.kind == akRegPair:
      if l.isClosure and srcL.kind == akScalar:
        return pairRep(p.toScalar(srcVr, itI64, false), p.f.emitIConst(itI64, 0), true, t, l)
      let (v0, v1, hasV1) = p.toPair(srcVr, l)
      return pairRep(v0, v1, hasV1, t, l)
    else:
      return memRep(p.toAddr(srcVr, srcL), l.size, t, l)
  of nkCast:
    let srcNode = n[1]
    let srcBase = if srcNode.typ != nil: srcNode.typ.skipTypes(abstractInst) else: nil
    let dstBase = if t != nil: t.skipTypes(abstractInst) else: nil
    if srcBase != nil and srcBase.kind in {tyVar, tyLent} and l.kind == akScalar:
      # Casting a `var`/`lent` (e.g. `cast[ptr NimSeqV2[T]](addr x)` where `addr x` simplifies to `x`)
      # reinterprets the address itself, not the loaded aggregate value.
      let addrV = p.genAddr(srcNode)
      return scalarRep(p.coerceInt(addrV, l.scalarTy, false), t, l)
    if dstBase != nil and dstBase.kind in {tyVar, tyLent} and
       (srcBase == nil or srcBase.kind notin {tyVar, tyLent, tyPtr, tyPointer, tyRef}):
      # `cast[var T](x)` yields the address of `x`
      return scalarRep(p.genAddr(srcNode), t, l)
    let srcL = classifyType(p.g.config, srcNode.typ)
    let srcVr = p.genExpr(srcNode)
    if l.kind == akVoid: return voidRep()
    if l.kind == akScalar and srcL.kind == akScalar:
      let sv = p.toScalar(srcVr, itVoid, false)
      let fromTy = p.f.valType(sv)
      if fromTy == l.scalarTy:
        return scalarRep(sv, t, l)
      if irTypeBytes(fromTy) == irTypeBytes(l.scalarTy) and (fromTy.isFloatIr != l.scalarTy.isFloatIr):
        return scalarRep(p.f.emitConvTo(opBitcast, l.scalarTy, sv), t, l)
      if fromTy.isIntIr and l.scalarTy.isIntIr:
        return scalarRep(p.f.emitIntCast(sv, l.scalarTy, false), t, l)
      # General bitcast via stack slot
      let sz = max(l.size, srcL.size)
      let slot = p.f.newSlot(sz, 8)
      let sa = p.f.emitStackAddr(slot, 0'i32)
      p.f.emitStore(sv, sa, 0'i32)
      return scalarRep(p.f.emitLoad(l.scalarTy, sa, 0'i32), t, l)
    else:
      # Aggregate/pointer bitcast via memory
      let sa = p.toAddr(srcVr, srcL)
      if l.kind == akScalar:
        return scalarRep(p.f.emitLoad(l.scalarTy, sa, 0'i32), t, l)
      elif l.kind == akRegPair:
        let (v0, v1, hasV1) = p.toPair(memRep(sa, l.size, t, l), l)
        return pairRep(v0, v1, hasV1, t, l)
      else:
        return memRep(sa, l.size, t, l)
  of nkStmtListExpr:
    for i in 0 ..< n.len - 1:
      p.genStmt(n[i])
    return p.genExpr(n[^1])
  of nkIfExpr:
    let mergeBlk = p.f.newBlock()
    var resSlot = ClifSlot(0)
    var resVar = ClifVar(0)
    if l.kind == akScalar:
      resVar = p.f.newVar(l.scalarTy)
    elif l.kind != akVoid:
      resSlot = p.f.newSlot(max(1, l.size), max(1, l.align))
    for i in 0 ..< n.len:
      let br = n[i]
      if br.kind == nkElifExpr:
        let cond = p.toBoolI8(p.toScalar(p.genExpr(br[0]), itI8, false))
        let thenBlk = p.f.newBlock()
        let elseBlk = p.f.newBlock()
        p.f.emitBrIf(cond, thenBlk, elseBlk)
        p.f.switchToBlock(thenBlk)
        let v = p.genExpr(br[1])
        if not p.f.isTerminated:
          if l.kind == akScalar: p.f.emitVarSet(resVar, p.toScalar(v, l.scalarTy, l.isSigned))
          elif l.kind != akVoid: p.storeVal(p.f.emitStackAddr(resSlot, 0'i32), v, l)
          p.f.emitJump(mergeBlk)
        p.f.switchToBlock(elseBlk)
      elif br.kind == nkElseExpr:
        let v = p.genExpr(br[0])
        if not p.f.isTerminated:
          if l.kind == akScalar: p.f.emitVarSet(resVar, p.toScalar(v, l.scalarTy, l.isSigned))
          elif l.kind != akVoid: p.storeVal(p.f.emitStackAddr(resSlot, 0'i32), v, l)
          p.f.emitJump(mergeBlk)
    if not p.f.isTerminated:
      p.f.emitJump(mergeBlk)
    p.f.switchToBlock(mergeBlk)
    if l.kind == akVoid: return voidRep()
    if l.kind == akScalar: return scalarRep(p.f.emitVarGet(resVar), t, l)
    let sa = p.f.emitStackAddr(resSlot, 0'i32)
    if l.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(memRep(sa, l.size, t, l), l)
      return pairRep(v0, v1, hasV1, t, l)
    return memRep(sa, l.size, t, l)
  of nkBlockExpr:
    let labelSym = if n[0].kind == nkSym: n[0].sym else: nil
    let exitBlk = p.f.newBlock()
    var resSlot = ClifSlot(0)
    var resVar = ClifVar(0)
    if l.kind == akScalar: resVar = p.f.newVar(l.scalarTy)
    elif l.kind != akVoid: resSlot = p.f.newSlot(max(1, l.size), max(1, l.align))
    p.blocks.add BlockTarget(sym: labelSym, exitBlk: exitBlk, finallyDepth: p.finallyStack.len)
    let v = p.genExpr(n[1])
    discard p.blocks.pop()
    if not p.f.isTerminated:
      if l.kind == akScalar: p.f.emitVarSet(resVar, p.toScalar(v, l.scalarTy, l.isSigned))
      elif l.kind != akVoid: p.storeVal(p.f.emitStackAddr(resSlot, 0'i32), v, l)
      p.f.emitJump(exitBlk)
    p.f.switchToBlock(exitBlk)
    if l.kind == akVoid: return voidRep()
    if l.kind == akScalar: return scalarRep(p.f.emitVarGet(resVar), t, l)
    let sa = p.f.emitStackAddr(resSlot, 0'i32)
    if l.kind == akRegPair:
      let (v0, v1, hasV1) = p.toPair(memRep(sa, l.size, t, l), l)
      return pairRep(v0, v1, hasV1, t, l)
    return memRep(sa, l.size, t, l)
  of nkCallKinds:
    if n.len > 0 and n[0].kind == nkSym and n[0].sym.magic != mNone:
      return p.genMagicCall(n, n[0].sym.magic)
    return p.genNormalCall(n)
  of nkPragmaBlock:
    return p.genExpr(n[^1])
  of nkLambdaKinds:
    if n.len > namePos and n[namePos].kind == nkSym:
      let fid = declareOrQueueProc(p.g, n[namePos].sym, p.idgen)
      return scalarRep(p.f.emitFuncAddr(fid), t, l)
    return p.zeroVal(t)
  of nkWhen:
    # Runtime branch of `when nimvm`
    if n.len >= 2 and n[1].len >= 1:
      return p.genExpr(n[1][0])
    return p.zeroVal(t)
  of nkStmtList:
    if n.len == 0: return voidRep()
    for i in 0 ..< n.len - 1:
      if p.f.isTerminated: return p.zeroVal(t)
      p.genStmt(n[i])
    if p.f.isTerminated: return p.zeroVal(t)
    return p.genExpr(n[^1])
  of nkTryStmt, nkHiddenTryStmt:
    return p.genTry(n, wantVal = l.kind != akVoid)
  of nkCaseStmt:
    return p.genCase(n, wantVal = l.kind != akVoid)
  else:
    return p.zeroVal(t)

# --- Statement & control-flow lowering ---

proc genTry(p: ProcCtx; n: PNode; wantVal: bool): ValRep =
  let t = n.typ
  let l = if wantVal: classifyType(p.g.config, t) else: TypeLayout(kind: akVoid, scalarTy: itVoid)
  let produceVal = wantVal and l.kind != akVoid

  var resSlot = ClifSlot(0)
  var resVar = ClifVar(0)
  if produceVal:
    if l.kind == akScalar:
      resVar = p.f.newVar(l.scalarTy)
      p.f.emitVarSet(resVar, p.toScalar(p.zeroVal(t), l.scalarTy, l.isSigned))
    else:
      resSlot = p.f.newSlot(max(1, l.size), max(1, l.align))
      p.f.emitMemSet(p.f.emitStackAddr(resSlot, 0'i32), p.f.emitIConst(itI8, 0), uint32(max(1, l.size)))

  template evalBranch(node: PNode) =
    if produceVal:
      let v = p.genExpr(node)
      if not p.f.isTerminated:
        if l.kind == akScalar: p.f.emitVarSet(resVar, p.toScalar(v, l.scalarTy, l.isSigned))
        else: p.storeVal(p.f.emitStackAddr(resSlot, 0'i32), v, l)
    else:
      p.genStmt(node)

  let hasFinally = n.len > 0 and n[^1].kind == nkFinally
  let finNode = if hasFinally: n[^1][0] else: nil
  let exceptEnd = if hasFinally: n.len - 1 else: n.len
  let hasExcept = exceptEnd > 1

  let errBlk = p.f.newBlock()
  let finBlk = if hasFinally: p.f.newBlock() else: InvalidBlock
  let afterBlk = p.f.newBlock()
  let excPendingVar = p.f.newVar(itI8)
  p.f.emitVarSet(excPendingVar, p.f.emitIConst(itI8, 0))

  # Push handler and run try body
  if hasFinally:
    p.finallyStack.add finNode
  p.excHandlers.add ExcHandler(errBlk: errBlk, finallyDepth: p.finallyStack.len)
  evalBranch(n[0])
  discard p.excHandlers.pop()
  if not p.f.isTerminated:
    p.f.emitJump(if hasFinally: finBlk else: afterBlk)

  # Exception handler block
  p.f.switchToBlock(errBlk)
  if hasExcept:
    let flagPtr = p.emitErrorFlagPtr()
    let (_, borrowFid) = getCompilerProcFunc(p.g, "nimBorrowCurrentException", p.idgen)
    let (_, popFid) = getCompilerProcFunc(p.g, "popCurrentException", p.idgen)
    let (_, checkFid) = getCompilerProcFunc(p.g, "isObjDisplayCheck", p.idgen)
    for i in 1 ..< exceptEnd:
      let br = n[i]
      if br.kind != nkExceptBranch: continue
      if br.len == 1:
        # Catch-all `except:`
        if flagPtr != InvalidVal:
          p.f.emitStore(p.f.emitIConst(itI8, 0), flagPtr, 0'i32)
        evalBranch(br[0])
        if popFid != InvalidFunc and not p.f.isTerminated:
          discard p.f.emitCall(popFid, [], [])
        if not p.f.isTerminated:
          p.f.emitJump(if hasFinally: finBlk else: afterBlk)
        break
      else:
        # Typed `except E1, E2:`
        let matchBlk = p.f.newBlock()
        let nextBranchBlk = p.f.newBlock()
        var matched = p.f.emitIConst(itI8, 0)
        if borrowFid != InvalidFunc and checkFid != InvalidFunc:
          let curExc = p.f.emitCall(borrowFid, [], [itI64])[0]
          let notNil = p.f.emitICmp(iccNe, curExc, p.f.emitIConst(itI64, 0))
          let chkBlk = p.f.newBlock()
          let chkDone = p.f.newBlock()
          let mVar = p.f.newVar(itI8)
          p.f.emitVarSet(mVar, p.f.emitIConst(itI8, 0))
          p.f.emitBrIf(notNil, chkBlk, chkDone)
          p.f.switchToBlock(chkBlk)
          let mtype = p.f.emitLoad(itI64, curExc, 0'i32)
          var anyOk = p.f.emitIConst(itI8, 0)
          for j in 0 ..< br.len - 1:
            let etNode = if br[j].kind == nkInfix and br[j].len >= 2: br[j][1] else: br[j]
            let et = etNode.typ.skipTypes({tyTypeDesc} + abstractPtrs + abstractInst)
            let depth = getObjDepth(et)
            if depth >= 0:
              let tok = genDisplayElem(MD5Digest(hashType(et, p.g.config)))
              let ok = p.f.emitCall(checkFid, [mtype, p.f.emitIConst(itI16, int64(depth)),
                                               p.f.emitIConst(itI32, int64(tok))], [itI8])[0]
              anyOk = p.f.emitBinOp(opBOr, anyOk, ok)
          p.f.emitVarSet(mVar, anyOk)
          p.f.emitJump(chkDone)
          p.f.switchToBlock(chkDone)
          matched = p.f.emitVarGet(mVar)
        p.f.emitBrIf(matched, matchBlk, nextBranchBlk)
        p.f.switchToBlock(matchBlk)
        if flagPtr != InvalidVal:
          p.f.emitStore(p.f.emitIConst(itI8, 0), flagPtr, 0'i32)
        evalBranch(br[^1])
        if popFid != InvalidFunc and not p.f.isTerminated:
          discard p.f.emitCall(popFid, [], [])
        if not p.f.isTerminated:
          p.f.emitJump(if hasFinally: finBlk else: afterBlk)
        p.f.switchToBlock(nextBranchBlk)

  # Unhandled exception falls through here
  if not p.f.isTerminated:
    p.f.emitVarSet(excPendingVar, p.f.emitIConst(itI8, 1))
    if hasFinally:
      p.f.emitJump(finBlk)
    else:
      p.emitUnwindJump()

  if hasFinally:
    discard p.finallyStack.pop()
    p.f.switchToBlock(finBlk)
    # Save and temporarily clear error flag while running finally body
    let flagPtr = p.emitErrorFlagPtr()
    var savedFlag = InvalidVal
    if flagPtr != InvalidVal:
      savedFlag = p.f.emitLoad(itI8, flagPtr, 0'i32)
      p.f.emitStore(p.f.emitIConst(itI8, 0), flagPtr, 0'i32)
    p.genStmt(finNode)
    if not p.f.isTerminated:
      if flagPtr != InvalidVal and savedFlag != InvalidVal:
        let curF = p.f.emitLoad(itI8, flagPtr, 0'i32)
        p.f.emitStore(p.f.emitBinOp(opBOr, curF, savedFlag), flagPtr, 0'i32)
      let pending = p.f.emitVarGet(excPendingVar)
      let rethrowBlk = p.f.newBlock()
      p.f.emitBrIf(pending, rethrowBlk, afterBlk)
      p.f.switchToBlock(rethrowBlk)
      p.emitUnwindJump()

  p.f.switchToBlock(afterBlk)
  if not produceVal: return voidRep()
  if l.kind == akScalar: return scalarRep(p.f.emitVarGet(resVar), t, l)
  let sa = p.f.emitStackAddr(resSlot, 0'i32)
  if l.kind == akRegPair:
    let (v0, v1, hasV1) = p.toPair(memRep(sa, l.size, t, l), l)
    return pairRep(v0, v1, hasV1, t, l)
  return memRep(sa, l.size, t, l)

proc genCase(p: ProcCtx; n: PNode; wantVal: bool): ValRep =
  let t = n.typ
  let l = if wantVal: classifyType(p.g.config, t) else: TypeLayout(kind: akVoid, scalarTy: itVoid)
  let produceVal = wantVal and l.kind != akVoid

  var resSlot = ClifSlot(0)
  var resVar = ClifVar(0)
  if produceVal:
    if l.kind == akScalar:
      resVar = p.f.newVar(l.scalarTy)
      p.f.emitVarSet(resVar, p.toScalar(p.zeroVal(t), l.scalarTy, l.isSigned))
    else:
      resSlot = p.f.newSlot(max(1, l.size), max(1, l.align))
      p.f.emitMemSet(p.f.emitStackAddr(resSlot, 0'i32), p.f.emitIConst(itI8, 0), uint32(max(1, l.size)))

  template evalBranch(node: PNode) =
    if produceVal:
      let v = p.genExpr(node)
      if not p.f.isTerminated:
        if l.kind == akScalar: p.f.emitVarSet(resVar, p.toScalar(v, l.scalarTy, l.isSigned))
        else: p.storeVal(p.f.emitStackAddr(resSlot, 0'i32), v, l)
    else:
      p.genStmt(node)

  template finishResult(): ValRep =
    if not produceVal: voidRep()
    elif l.kind == akScalar: scalarRep(p.f.emitVarGet(resVar), t, l)
    else:
      let sa = p.f.emitStackAddr(resSlot, 0'i32)
      if l.kind == akRegPair:
        let (v0, v1, hasV1) = p.toPair(memRep(sa, l.size, t, l), l)
        pairRep(v0, v1, hasV1, t, l)
      else:
        memRep(sa, l.size, t, l)

  let discrNode = n[0]
  let discrT = discrNode.typ.skipTypes(abstractVarRange)
  let isStr = discrT.kind in {tyString, tyCstring}
  let endBlk = p.f.newBlock()

  if isStr:
    let dv = p.genExpr(discrNode)
    let isCstr = discrT.kind == tyCstring
    let (_, eqStrFid) = getCompilerProcFunc(p.g, if isCstr: "eqCstrings" else: "eqStrings", p.idgen)
    for i in 1 ..< n.len:
      let br = n[i]
      if br.kind == nkOfBranch:
        var matched = p.f.emitIConst(itI8, 0)
        for j in 0 ..< br.len - 1:
          let cv = p.genExpr(br[j])
          if eqStrFid != InvalidFunc:
            let eq =
              if isCstr:
                p.f.emitCall(eqStrFid, [p.toScalar(dv, itI64, false), p.toScalar(cv, itI64, false)], [itI8])[0]
              else:
                let sl = classifyType(p.g.config, discrT)
                let (a0, a1, _) = p.toPair(dv, sl)
                let (b0, b1, _) = p.toPair(cv, sl)
                p.f.emitCall(eqStrFid, [a0, a1, b0, b1], [itI8])[0]
            matched = p.f.emitBinOp(opBOr, matched, eq)
        let bodyBlk = p.f.newBlock()
        let nextBlk = p.f.newBlock()
        p.f.emitBrIf(matched, bodyBlk, nextBlk)
        p.f.switchToBlock(bodyBlk)
        evalBranch(br[^1])
        if not p.f.isTerminated: p.f.emitJump(endBlk)
        p.f.switchToBlock(nextBlk)
      elif br.kind == nkElse:
        evalBranch(br[0])
        if not p.f.isTerminated: p.f.emitJump(endBlk)
    if not p.f.isTerminated: p.f.emitJump(endBlk)
    p.f.switchToBlock(endBlk)
    return finishResult()

  # Integer / Enum / Char / Bool case statement
  let dl = classifyType(p.g.config, discrT)
  let dv = p.toScalar(p.genExpr(discrNode), dl.scalarTy, dl.isSigned)

  # Check if all branches are single constant integers (can use Switch!)
  var canSwitch = true
  var seenVals = initHashSet[uint64]()
  var switchCases: seq[(uint64, ClifBlock)] = @[]
  var branchBlks: seq[tuple[blk: ClifBlock, body: PNode]] = @[]
  var elseBody: PNode = nil

  for i in 1 ..< n.len:
    let br = n[i]
    if br.kind == nkOfBranch:
      for j in 0 ..< br.len - 1:
        if br[j].kind notin {nkCharLit..nkUInt64Lit}:
          canSwitch = false
          break
    elif br.kind == nkElse:
      elseBody = br[0]

  if canSwitch:
    let defBlk = p.f.newBlock()
    for i in 1 ..< n.len:
      let br = n[i]
      if br.kind == nkOfBranch:
        let bBlk = p.f.newBlock()
        branchBlks.add (bBlk, br[^1])
        for j in 0 ..< br.len - 1:
          let key = cast[uint64](br[j].intVal)
          if key notin seenVals:
            seenVals.incl key
            switchCases.add (key, bBlk)
    let switchVal = p.coerceInt(dv, itI64, dl.isSigned)
    p.f.emitSwitch(switchVal, defBlk, switchCases)
    for bb in branchBlks:
      p.f.switchToBlock(bb.blk)
      evalBranch(bb.body)
      if not p.f.isTerminated: p.f.emitJump(endBlk)
    p.f.switchToBlock(defBlk)
    if elseBody != nil:
      evalBranch(elseBody)
    if not p.f.isTerminated: p.f.emitJump(endBlk)
    p.f.switchToBlock(endBlk)
  else:
    # General range + value branch chain
    let ccGe = if dl.isSigned: iccSge else: iccUge
    let ccLe = if dl.isSigned: iccSle else: iccUle
    for i in 1 ..< n.len:
      let br = n[i]
      if br.kind == nkOfBranch:
        var matched = p.f.emitIConst(itI8, 0)
        for j in 0 ..< br.len - 1:
          let item = br[j]
          if item.kind == nkRange:
            let lo = p.toScalar(p.genExpr(item[0]), dl.scalarTy, dl.isSigned)
            let hi = p.toScalar(p.genExpr(item[1]), dl.scalarTy, dl.isSigned)
            let inR = p.f.emitBinOp(opBAnd, p.f.emitICmp(ccGe, dv, lo), p.f.emitICmp(ccLe, dv, hi))
            matched = p.f.emitBinOp(opBOr, matched, inR)
          else:
            let cv = p.toScalar(p.genExpr(item), dl.scalarTy, dl.isSigned)
            matched = p.f.emitBinOp(opBOr, matched, p.f.emitICmp(iccEq, dv, cv))
        let bodyBlk = p.f.newBlock()
        let nextBlk = p.f.newBlock()
        p.f.emitBrIf(matched, bodyBlk, nextBlk)
        p.f.switchToBlock(bodyBlk)
        evalBranch(br[^1])
        if not p.f.isTerminated: p.f.emitJump(endBlk)
        p.f.switchToBlock(nextBlk)
      elif br.kind == nkElse:
        evalBranch(br[0])
        if not p.f.isTerminated: p.f.emitJump(endBlk)
    if not p.f.isTerminated: p.f.emitJump(endBlk)
    p.f.switchToBlock(endBlk)
  return finishResult()

proc genStmt(p: ProcCtx; n: PNode) =
  if n == nil or p.f.isTerminated: return
  case n.kind
  of nkEmpty, nkCommentStmt, nkTypeSection, nkConstSection, nkImportStmt,
     nkFromStmt, nkExportStmt, nkExportExceptStmt, nkIncludeStmt,
     nkImportExceptStmt, nkIteratorDef, nkMacroDef, nkTemplateDef,
     nkMixinStmt, nkBindStmt, nkStaticStmt, nkNilLit, nkReplayAction:
    discard
  of nkProcDef, nkFuncDef, nkMethodDef, nkConverterDef:
    if n.len > genericParamsPos and n[genericParamsPos].kind == nkEmpty and
       n.len > namePos and n[namePos].kind == nkSym:
      let prc = n[namePos].sym
      if prc.skipGenericOwner.kind == skModule and sfCompileTime notin prc.flags and
         sfExportc in prc.flags and sfCompilerProc notin prc.flags:
        discard declareOrQueueProc(p.g, prc, p.idgen)
  of nkPragma:
    for i in 0 ..< n.len:
      let it = n[i]
      case whichPragma(it)
      of wPush:
        processPushBackendOption(p.g.config, p.optionsStack, p.options, n, i + 1)
      of wPop:
        processPopBackendOption(p.g.config, p.optionsStack, p.options)
      else:
        discard
  of nkWhen:
    # Runtime branch of `when nimvm`
    if n.len >= 2 and n[1].len >= 1:
      p.genStmt(n[1][0])
  of nkStmtList, nkStmtListExpr:
    for child in n:
      if p.f.isTerminated: break
      p.genStmt(child)
  of nkVarSection, nkLetSection:
    for def in n:
      if def.kind == nkIdentDefs:
        let initNode = def[^1]
        for i in 0 ..< def.len - 2:
          let vNode = def[i].skipPragmaExpr
          if vNode.kind != nkSym:
            # e.g. lambdalifting rewrites captured `var state = base` into `env.state = base`
            if initNode.kind != nkEmpty:
              let val = p.genExpr(initNode)
              p.assignToNode(vNode, val)
            continue
          let s = vNode.sym
          if sfCompileTime in s.flags: continue
          let isGlobal = sfGlobal in s.flags or (p.owner != nil and p.owner.kind == skModule)
          if isGlobal:
            if sfImportc in s.flags: continue
            discard p.g.ensureGlobal(s, p.idgen)
            if initNode.kind != nkEmpty:
              let val = p.genExpr(initNode)
              p.assignToNode(vNode, val)
          else:
            let hasInit = initNode.kind != nkEmpty
            discard p.allocLocal(s, zeroInit = not hasInit)
            if hasInit:
              let val = p.genExpr(initNode)
              p.assignToNode(vNode, val)
      elif def.kind == nkVarTuple:
        let initVal = p.genExpr(def[^1])
        let tupT = def[^1].typ.skipTypes(abstractInst)
        let baseAddr = p.toAddr(initVal, classifyType(p.g.config, tupT))
        for i in 0 ..< def.len - 2:
          let vNode = def[i].skipPragmaExpr
          if vNode.kind != nkSym:
            let fOff = getTupleFieldOffset(p.g.config, tupT, i)
            let fl = classifyType(p.g.config, vNode.typ)
            let fAddr = if fOff == 0: baseAddr
                        else: p.f.emitBinOp(opIAdd, baseAddr, p.f.emitIConst(itI64, int64(fOff)))
            p.assignToNode(vNode, memRep(fAddr, fl.size, vNode.typ, fl))
            continue
          let s = vNode.sym
          let fOff = getTupleFieldOffset(p.g.config, tupT, i)
          let fl = classifyType(p.g.config, s.typ)
          let fAddr = if fOff == 0: baseAddr
                      else: p.f.emitBinOp(opIAdd, baseAddr, p.f.emitIConst(itI64, int64(fOff)))
          let fRep = memRep(fAddr, fl.size, s.typ, fl)
          if sfGlobal in s.flags or (p.owner != nil and p.owner.kind == skModule):
            if sfImportc notin s.flags:
              discard p.g.ensureGlobal(s, p.idgen)
          else:
            discard p.allocLocal(s, zeroInit = false)
          p.assignToNode(vNode, fRep)
  of nkAsgn, nkFastAsgn, nkSinkAsgn:
    if nfPreventCg notin n.flags:
      let rhs = p.genExpr(n[1])
      p.assignToNode(n[0], rhs)
  of nkIfStmt, nkIfExpr:
    let endBlk = p.f.newBlock()
    for br in n:
      if br.kind in {nkElifBranch, nkElifExpr}:
        let cond = p.toBoolI8(p.toScalar(p.genExpr(br[0]), itI8, false))
        let thenBlk = p.f.newBlock()
        let elseBlk = p.f.newBlock()
        p.f.emitBrIf(cond, thenBlk, elseBlk)
        p.f.switchToBlock(thenBlk)
        p.genStmt(br[1])
        if not p.f.isTerminated: p.f.emitJump(endBlk)
        p.f.switchToBlock(elseBlk)
      elif br.kind in {nkElse, nkElseExpr}:
        p.genStmt(br[0])
        if not p.f.isTerminated: p.f.emitJump(endBlk)
    if not p.f.isTerminated: p.f.emitJump(endBlk)
    p.f.switchToBlock(endBlk)
  of nkWhileStmt:
    let hdrBlk = p.f.newBlock()
    let bodyBlk = p.f.newBlock()
    let exitBlk = p.f.newBlock()
    p.f.emitJump(hdrBlk)
    p.f.switchToBlock(hdrBlk)
    let cond = p.toBoolI8(p.toScalar(p.genExpr(n[0]), itI8, false))
    p.f.emitBrIf(cond, bodyBlk, exitBlk)
    p.f.switchToBlock(bodyBlk)
    p.blocks.add BlockTarget(sym: nil, exitBlk: exitBlk, finallyDepth: p.finallyStack.len)
    p.genStmt(n[1])
    discard p.blocks.pop()
    if not p.f.isTerminated: p.f.emitJump(hdrBlk)
    p.f.switchToBlock(exitBlk)
  of nkBlockStmt:
    let labelSym = if n[0].kind == nkSym: n[0].sym else: nil
    let exitBlk = p.f.newBlock()
    p.blocks.add BlockTarget(sym: labelSym, exitBlk: exitBlk, finallyDepth: p.finallyStack.len)
    p.genStmt(n[1])
    discard p.blocks.pop()
    if not p.f.isTerminated: p.f.emitJump(exitBlk)
    p.f.switchToBlock(exitBlk)
  of nkBreakStmt:
    var targetIdx = p.blocks.len - 1
    if n.len > 0 and n[0].kind == nkSym:
      let targetSym = n[0].sym
      for i in countdown(p.blocks.len - 1, 0):
        if p.blocks[i].sym == targetSym:
          targetIdx = i
          break
    if targetIdx >= 0:
      let tgt = p.blocks[targetIdx]
      let saved = p.finallyStack
      for i in countdown(saved.len - 1, tgt.finallyDepth):
        p.finallyStack.setLen(i)
        p.genStmt(saved[i])
      p.finallyStack = saved
      if not p.f.isTerminated:
        p.f.emitJump(tgt.exitBlk)
  of nkCaseStmt:
    discard p.genCase(n, wantVal = false)
  of nkReturnStmt:
    if n.len > 0 and n[0].kind != nkEmpty:
      if n[0].kind in {nkAsgn, nkFastAsgn, nkSinkAsgn, nkStmtList, nkIfStmt,
                       nkCaseStmt, nkTryStmt, nkHiddenTryStmt, nkBlockStmt,
                       nkWhileStmt, nkVarSection, nkLetSection, nkDiscardStmt,
                       nkRaiseStmt, nkBreakStmt, nkContinueStmt} or n[0].typ == nil:
        p.genStmt(n[0])
      else:
        let rv = p.genExpr(n[0])
        if p.resultSym != nil:
          p.assignToNode(newSymNode(p.resultSym), rv)
        elif p.hasSret:
          p.storeVal(p.sretVal, rv, p.retLayout)
        else:
          let saved = p.finallyStack
          for i in countdown(saved.len - 1, 0):
            p.finallyStack.setLen(i)
            p.genStmt(saved[i])
          p.finallyStack = saved
          if not p.f.isTerminated:
            if p.retLayout.kind == akScalar:
              p.f.emitReturn([p.toScalar(rv, p.retLayout.scalarTy, p.retLayout.isSigned)])
            elif p.retLayout.kind == akRegPair:
              let (v0, v1, hasV1) = p.toPair(rv, p.retLayout)
              if hasV1: p.f.emitReturn([v0, v1])
              else: p.f.emitReturn([v0])
            else:
              p.f.emitReturn([])
          return
    let saved = p.finallyStack
    for i in countdown(saved.len - 1, 0):
      p.finallyStack.setLen(i)
      p.genStmt(saved[i])
    p.finallyStack = saved
    p.emitLeaveReturn()
  of nkDiscardStmt:
    if n.len > 0 and n[0].kind != nkEmpty:
      discard p.genExpr(n[0])
  of nkTryStmt, nkHiddenTryStmt:
    discard p.genTry(n, wantVal = false)
  of nkRaiseStmt:
    if n.len == 0 or n[0].kind == nkEmpty:
      let (_, reFid) = getCompilerProcFunc(p.g, "reraiseException", p.idgen)
      if reFid != InvalidFunc:
        discard p.f.emitCall(reFid, [], [])
      p.emitUnwindJump()
    else:
      let excVal = p.toScalar(p.genExpr(n[0]), itI64, false)
      let (_, raiseFid) = getCompilerProcFunc(p.g, "raiseExceptionEx", p.idgen)
      if raiseFid != InvalidFunc:
        let eTyp = n[0].typ.skipTypes(abstractPtrs + abstractInst)
        let eName = if eTyp.sym != nil: eTyp.sym.name.s else: "Exception"
        let pName = if p.owner != nil: p.owner.name.s else: "main"
        let fName = toFilename(p.g.config, n.info)
        let eStr = p.f.emitDataAddr(p.g.getCStringData(eName))
        let pStr = p.f.emitDataAddr(p.g.getCStringData(pName))
        let fStr = p.f.emitDataAddr(p.g.getCStringData(fName))
        let lineNo = p.f.emitIConst(itI64, int64(n.info.line))
        discard p.f.emitCall(raiseFid, [excVal, eStr, pStr, fStr, lineNo], [])
      p.emitUnwindJump()
  of nkPragmaBlock:
    p.genStmt(n[^1])
  of nkAsmStmt:
    # Inline asm is not supported directly in Cranelift IR
    discard
  else:
    discard p.genExpr(n)

# --- Function body compilation ---

proc compileProcBody(g: ClifGen; s: PSym; idgen: IdGenerator) =
  let fid = declareOrQueueProc(g, s, idgen)
  if g.ir.funcs[fid.int].linkage == lkImport: return

  let rawBody = safeGetBody(g.graph, s)
  var body: PNode = nil
  if rawBody != nil and rawBody.kind != nkEmpty:
    body = transformBody(g.graph, idgen, s, {useCache})
    if sfInjectDestructors in s.flags and sfGeneratedOp notin s.flags:
      body = injectDestructorCalls(g.graph, idgen, s, body)

  let isClos = s.typ != nil and s.typ.kind == tyProc and s.typ.callConv == ccClosure
  let built = buildProcSig(g.config, g.ir, s.typ, isClos)
  let f = g.ir.defineFunc(fid)

  let inSys = s.getModule != nil and sfSystemModule in s.getModule.flags and
              s.name.s in ["nimErrorFlag", "nimTestErrorFlag", "raiseExceptionEx",
                           "reraiseException", "nimBorrowCurrentException",
                           "popCurrentException", "nimNewObj", "nimNewObjUninit",
                           "nimRawDispose", "nimDecRefIsLast", "nimIncRef",
                           "isObjDisplayCheck", "nimCopyMem", "nimZeroMem", "nimSetMem"]

  let p = ProcCtx(
    g: g,
    f: f,
    owner: s,
    idgen: idgen,
    retLayout: built.retLayout,
    hasSret: built.hasSret,
    hasEnv: built.hasEnv,
    locals: initTable[int, LocalInfo](),
    addrTaken: initIntSet(),
    blocks: @[],
    excHandlers: @[],
    finallyStack: @[],
    options: s.options,
    inSystemNoExc: inSys
  )

  scanAddrTaken(body, p.addrTaken)

  # Bind incoming ABI parameters
  var pIdx = 0
  if built.hasSret:
    p.sretVal = f.emitParam(pIdx)
    inc pIdx

  let pt = s.typ.skipTypes(abstractInst)
  if pt.kind == tyProc and pt.n != nil:
    for i in 1 ..< pt.n.len:
      if pt.n[i].kind != nkSym: continue
      let paramSym = pt.n[i].sym
      let pl = classifyType(g.config, paramSym.typ)
      let pBase = paramSym.typ.skipTypes(abstractInst)
      case pl.kind
      of akVoid:
        discard
      of akScalar:
        let pv = f.emitParam(pIdx)
        inc pIdx
        if pBase.kind in {tyVar, tyLent}:
          let v = f.newVar(itI64)
          f.emitVarSet(v, pv)
          p.locals[paramSym.id] = LocalInfo(kind: lkPtr, varId: v, typ: paramSym.typ, layout: pl)
        elif paramSym.id in p.addrTaken:
          let slot = f.newSlot(max(1, pl.size), max(1, pl.align))
          f.emitStore(pv, f.emitStackAddr(slot, 0'i32), 0'i32)
          p.locals[paramSym.id] = LocalInfo(kind: lkSlot, slotId: slot, typ: paramSym.typ, layout: pl)
        else:
          let v = f.newVar(pl.scalarTy)
          f.emitVarSet(v, pv)
          p.locals[paramSym.id] = LocalInfo(kind: lkVar, varId: v, typ: paramSym.typ, layout: pl)
      of akRegPair:
        if pl.isOpenArray:
          let ptrP = f.emitParam(pIdx)
          let lenP = f.emitParam(pIdx + 1)
          pIdx += 2
          let pv = f.newVar(itI64)
          let lv = f.newVar(itI64)
          f.emitVarSet(pv, ptrP)
          f.emitVarSet(lv, lenP)
          p.locals[paramSym.id] = LocalInfo(kind: lkOpenArray, varId: pv, lenVarId: lv,
                                            typ: paramSym.typ, layout: pl)
        else:
          let slot = f.newSlot(max(1, pl.size), max(1, pl.align))
          let sa = f.emitStackAddr(slot, 0'i32)
          let v0 = f.emitParam(pIdx)
          inc pIdx
          f.emitStore(v0, sa, 0'i32)
          if pl.regTypes.len >= 2:
            let v1 = f.emitParam(pIdx)
            inc pIdx
            f.emitStore(v1, sa, 8'i32)
          p.locals[paramSym.id] = LocalInfo(kind: lkSlot, slotId: slot, typ: paramSym.typ, layout: pl)
      of akMemory:
        let ptrP = f.emitParam(pIdx)
        inc pIdx
        let v = f.newVar(itI64)
        f.emitVarSet(v, ptrP)
        p.locals[paramSym.id] = LocalInfo(kind: lkPtr, varId: v, typ: paramSym.typ, layout: pl)

  if built.hasEnv and pIdx < f.sig.params.len:
    p.envVal = f.emitParam(pIdx)
    # Bind hidden closure env parameter (`:envP` via `lambdalifting.getEnvParam`)
    let envSym = getEnvParam(s)
    if envSym != nil:
      let ev = f.newVar(itI64)
      f.emitVarSet(ev, p.envVal)
      p.locals[envSym.id] = LocalInfo(kind: lkVar, varId: ev, typ: envSym.typ,
                                      layout: classifyType(g.config, envSym.typ))
    elif s.ast != nil and s.ast.len > paramsPos and s.ast[paramsPos].kind == nkFormalParams:
      for k in 1 ..< s.ast[paramsPos].len:
        let pn = s.ast[paramsPos][k]
        if pn.kind == nkSym and pn.sym.name.s in [":envP", "ClE_0"]:
          let ev = f.newVar(itI64)
          f.emitVarSet(ev, p.envVal)
          p.locals[pn.sym.id] = LocalInfo(kind: lkVar, varId: ev, typ: pn.sym.typ,
                                          layout: classifyType(g.config, pn.sym.typ))

  # Bind `result` variable if present
  if s.ast != nil and s.ast.len > resultPos and s.ast[resultPos].kind == nkSym:
    p.resultSym = s.ast[resultPos].sym
    discard p.allocLocal(p.resultSym, zeroInit = true)

  p.genStmt(body)
  p.emitLeaveReturn()

proc compileModuleInit(g: ClifGen; m: ClifMod) =
  let sigId = g.ir.internSig([], [], ccSystemV, 0'u8)
  let initName = "nim_init_" & mangleSym(g.config, m.module)
  let fid = g.ir.declareFunc(initName, sigId, lkLocal)
  m.initFuncId = fid
  let f = g.ir.defineFunc(fid)

  let idgen = if m.idgen != nil: m.idgen else: idGeneratorFromModule(m.module)
  let p = ProcCtx(
    g: g,
    f: f,
    owner: m.module,
    idgen: idgen,
    retLayout: TypeLayout(kind: akVoid, scalarTy: itVoid),
    locals: initTable[int, LocalInfo](),
    addrTaken: initIntSet(),
    blocks: @[],
    excHandlers: @[],
    finallyStack: @[],
    options: g.config.options,
    inSystemNoExc: sfSystemModule in m.module.flags
  )

  var combined = newNodeI(nkStmtList, m.module.info)
  for st in m.topStmts:
    if st != nil and st.kind != nkEmpty:
      combined.add st
  if m.finalNode != nil and m.finalNode.kind != nkEmpty:
    combined.add m.finalNode

  if combined.len > 0:
    var transformed = transformStmt(g.graph, idgen, m.module, combined)
    if sfInjectDestructors in m.module.flags:
      transformed = injectDestructorCalls(g.graph, idgen, m.module, transformed)
    scanAddrTaken(transformed, p.addrTaken)
    p.genStmt(transformed)

  if not f.isTerminated:
    f.emitReturn([])

# --- Pipeline hooks (called from pipelines.nim) ---

proc setupClifgen*(graph: ModuleGraph; module: PSym; idgen: IdGenerator): PPassContext =
  let g = getClifGen(graph)
  if sfMainModule in module.flags or g.mainIdgen == nil:
    g.mainIdgen = idgen
  let m = ClifMod(module: module, idgen: idgen, topStmts: @[], initFuncId: InvalidFunc)
  g.modules.add m
  g.modMap[module.id] = m
  result = m

proc processClifgen*(b: PPassContext; n: PNode): PNode =
  result = n
  if b == nil or n == nil: return
  let m = ClifMod(b)
  if n.kind != nkEmpty:
    m.topStmts.add n

proc finalClifgen*(graph: ModuleGraph; b: PPassContext; n: PNode): PNode =
  result = n
  if b == nil: return
  let g = getClifGen(graph)
  let m = ClifMod(b)
  var fin = if n != nil: n else: newNodeI(nkStmtList, m.module.info)
  if sfMainModule in m.module.flags and graph.globalDestructors.len > 0:
    if fin.kind != nkStmtList:
      var sl = newNodeI(nkStmtList, m.module.info)
      sl.add fin
      fin = sl
    for i in countdown(high(graph.globalDestructors), 0):
      fin.add graph.globalDestructors[i]
  m.finalNode = fin
  g.finishedMods.add m

# --- Tool discovery, shim compilation, and AOT/JIT execution ---

proc findNimclifBin(conf: ConfigRef): string =
  if conf.clifToolPath.len > 0:
    if fileExists(conf.clifToolPath):
      return conf.clifToolPath
    rawMessage(conf, errGenerated,
      "Specified --clifBin binary does not exist: " & conf.clifToolPath)
    return ""
  let envBin = getEnv("NIMCLIF_BIN")
  if envBin.len > 0 and fileExists(envBin):
    return envBin
  let appDir = getAppFilename().splitFile().dir
  let besideNim = appDir / "nimclif"
  if fileExists(besideNim):
    return besideNim
  let prefixDir = conf.getPrefixDir().string
  for cand in [
    prefixDir / "bin" / "nimclif",
    prefixDir / "tools" / "cranelift" / "target" / "release" / "nimclif",
    prefixDir / "tools" / "cranelift" / "target" / "debug" / "nimclif"
  ]:
    if fileExists(cand):
      return cand
  result = findExe("nimclif")

proc buildCShim(g: ClifGen; nimcache: string; baseName: string; isJit: bool): string =
  if not g.hasShims or g.shimFuncs.len == 0:
    return ""
  var code = newStringOfCap(4096)
  code.add "/* Auto-generated Cranelift hybrid C shim */\n"
  code.add "#include <stdint.h>\n"
  code.add "#include <stddef.h>\n"
  code.add "#include <stdbool.h>\n"
  code.add "#include <stdlib.h>\n"
  code.add "#include <stdio.h>\n"
  code.add "#include <string.h>\n"
  code.add "#include <errno.h>\n"
  for h in g.shimHeaders:
    code.add h & "\n"
  code.add "\n"
  for fn in g.shimFuncs:
    code.add fn & "\n"

  let hashTag = ($secureHash(code))[0..11]
  let cPath = nimcache / (baseName & "_clif_shim_" & hashTag & ".c")
  let outExt = if isJit: ".so" else: ".o"
  let outPath = nimcache / (baseName & "_clif_shim_" & hashTag & outExt)

  if not fileExists(cPath):
    writeFile(cPath, code)
  if not fileExists(outPath):
    let libInc = g.config.libpath.string
    let cmd =
      if isJit:
        "gcc -O1 -shared -fPIC -I" & quoteShell(libInc) & " " &
        quoteShell(cPath) & " -o " & quoteShell(outPath)
      else:
        "gcc -O1 -fPIC -c -I" & quoteShell(libInc) & " " &
        quoteShell(cPath) & " -o " & quoteShell(outPath)
    let (outp, exitCode) = execCmdEx(cmd)
    if exitCode != 0:
      rawMessage(g.config, errGenerated, "Cranelift C-shim compilation failed:\n" & cmd & "\n" & outp)
  result = outPath

proc finishClifProgram*(graph: ModuleGraph) =
  let conf = graph.config
  if conf.errorCounter > 0: return
  let g = getClifGen(graph)
  if g.mainIdgen == nil:
    if g.finishedMods.len > 0:
      g.mainIdgen = g.finishedMods[^1].idgen
    else:
      return

  # 1. Generate method dispatchers if any
  generateIfMethodDispatchers(graph, g.mainIdgen)
  for disp in getDispatchers(graph):
    discard declareOrQueueProc(g, disp, g.mainIdgen)

  # 2. Emit module init functions in topological finish order
  for m in g.finishedMods:
    g.compileModuleInit(m)

  # 3. Emit `NimMainModule` calling every module init in order
  let voidSig = g.ir.internSig([], [], ccSystemV, 0'u8)
  let mainModFid = g.ir.declareFunc("NimMainModule", voidSig, lkExport)
  let mainModFn = g.ir.defineFunc(mainModFid)
  for m in g.finishedMods:
    if m.initFuncId != InvalidFunc:
      discard mainModFn.emitCall(m.initFuncId, [], [])
  let (_, testErrFid) = getCompilerProcFunc(g, "nimTestErrorFlag", g.mainIdgen)
  if testErrFid != InvalidFunc:
    discard mainModFn.emitCall(testErrFid, [], [])
  mainModFn.emitReturn([])

  # 4. Emit `NimMain`
  let nimMainFid = g.ir.declareFunc("NimMain", voidSig, lkExport)
  let nimMainFn = g.ir.defineFunc(nimMainFid)
  discard nimMainFn.emitCall(mainModFid, [], [])
  nimMainFn.emitReturn([])

  # 5. Drain demand-driven proc worklist until fixpoint (before C `main` so
  # `cmdCount`/`cmdLine`/`programResult` referenced by any proc are discovered)
  var wIdx = 0
  while wIdx < g.worklist.len:
    let (prc, idgen) = g.worklist[wIdx]
    inc wIdx
    g.compileProcBody(prc, idgen)

  # 6. Emit C `main(argc: i32, argv: i64): i32` entrypoint unless --noMain / --app:lib
  if {optNoMain, optGenDynLib, optGenStaticLib} * conf.globalOptions == {}:
    let mainSig = g.ir.internSig([itI32, itI64], [itI32], ccSystemV, 0'u8)
    let cMainFid = g.ir.declareFunc("main", mainSig, lkExport)
    let cMainFn = g.ir.defineFunc(cMainFid)
    let argc = cMainFn.emitParam(0)
    let argv = cMainFn.emitParam(1)
    if g.cmdCountData != InvalidData:
      cMainFn.emitStore(argc, cMainFn.emitDataAddr(g.cmdCountData), 0'i32)
    if g.cmdLineData != InvalidData:
      cMainFn.emitStore(argv, cMainFn.emitDataAddr(g.cmdLineData), 0'i32)
    discard cMainFn.emitCall(nimMainFid, [], [])
    let exitCode =
      if g.programResultData != InvalidData:
        cMainFn.emitIntCast(cMainFn.emitLoad(itI64, cMainFn.emitDataAddr(g.programResultData), 0'i32), itI32, true)
      else:
        cMainFn.emitIConst(itI32, 0)
    cMainFn.emitReturn([exitCode])
    g.ir.entryFuncId = cMainFid.uint32
  else:
    g.ir.entryFuncId = nimMainFid.uint32

  # 7. Serialize NCLF v1 binary IR to nimcache
  let nimcacheDir = getNimcacheDir(conf).string
  createDir(nimcacheDir)
  let nclfPath = nimcacheDir / (conf.projectName & ".nclf")
  let nclfBytes = g.ir.serialize()
  writeFile(nclfPath, nclfBytes)

  let isJit = conf.clifMode == "jit"
  let shimPath = g.buildCShim(nimcacheDir, conf.projectName, isJit)

  if optCompileOnly in conf.globalOptions:
    rawMessage(conf, hintSuccess, nclfPath)
    return

  let nimclif = findNimclifBin(conf)
  if nimclif.len == 0:
    if conf.errorCounter == 0:
      rawMessage(conf, errGenerated,
        "Cannot find 'nimclif' binary. Build it once with `mise run build-cranelift` " &
        "(or `cargo build --release --manifest-path tools/cranelift/Cargo.toml` and copy to bin/nimclif), " &
        "or pass --clifBin:<path> / set NIMCLIF_BIN. NCLF IR written to: " & nclfPath)
    return

  let dumpPath = nclfPath & ".clif"
  let optFlag = optOptimizeSpeed in conf.options or isDefined(conf, "release")
  if isJit:
    var cmd = quoteShell(nimclif) & " jit " & quoteShell(nclfPath) &
      " --argv0 " & quoteShell(conf.projectName)
    if shimPath.len > 0:
      cmd.add " --load-lib " & quoteShell(shimPath)
    if optFlag: cmd.add " --opt"
    if conf.clifDump: cmd.add " --dump-clif " & quoteShell(dumpPath)
    if conf.clifVerify: cmd.add " --verify"
    if conf.arguments.len > 0:
      cmd.add " -- " & conf.arguments
    execExternalProgram(conf, cmd)
  else:
    # AOT mode: nimclif aot -> .o -> gcc link -> executable
    let objPath = nimcacheDir / (conf.projectName & ".clif.o")
    var aotCmd = quoteShell(nimclif) & " aot " & quoteShell(nclfPath) & " -o " & quoteShell(objPath)
    if optFlag: aotCmd.add " --opt"
    if conf.clifDump: aotCmd.add " --dump-clif " & quoteShell(dumpPath)
    if conf.clifVerify: aotCmd.add " --verify"
    execExternalProgram(conf, aotCmd)

    if optNoLinking in conf.globalOptions:
      rawMessage(conf, hintSuccess, objPath)
      return

    let outFile = conf.prepareToWriteOutput().string
    var linkCmd = "gcc " & quoteShell(objPath)
    if shimPath.len > 0:
      linkCmd.add " " & quoteShell(shimPath)
    if optGenDynLib in conf.globalOptions:
      linkCmd.add " -shared"
    linkCmd.add " -o " & quoteShell(outFile)
    if conf.linkOptions.len > 0:
      linkCmd.add " " & conf.linkOptions
    if conf.linkOptionsCmd.len > 0:
      linkCmd.add " " & conf.linkOptionsCmd
    linkCmd.add " -lm -ldl -lpthread"
    execExternalProgram(conf, linkCmd)
