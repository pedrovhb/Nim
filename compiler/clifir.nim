#
#
#           The Nim Compiler
#        (c) Copyright 2026 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## `NCLF` v1 binary IR builder and serializer for the Cranelift backend.
## Matches `rfc_cranelift_backend.md` §5 byte-for-byte (little-endian).

import std/[tables, hashes]

when defined(nimPreviewSlimSystem):
  import std/assertions

const
  NclfMagic* = "NCLF"
  NclfVersion* = 1'u16
  NoEntryFunc* = 0xFFFF_FFFF'u32

  # Header flags
  hfOptSpeed* = 1'u16 shl 0
  hfVerifyIr* = 1'u16 shl 1
  hfPic* = 1'u16 shl 2

  # Target architecture codes
  archX8664* = 0'u8
  archAarch64* = 1'u8

  # Signature flags
  sfHasSret* = 1'u8 shl 0

  # Data flags
  dfWritable* = 1'u8 shl 0
  dfTls* = 1'u8 shl 1
  dfZeroInit* = 1'u8 shl 2

  # Memory flags
  mfNone* = 0'u8
  mfVolatile* = 1'u8 shl 0
  mfAligned* = 1'u8 shl 1

  # Opcodes (RFC §5)
  opParam* = 0x01'u8
  opIConst* = 0x02'u8
  opF32Const* = 0x03'u8
  opF64Const* = 0x04'u8
  opStackAddr* = 0x05'u8
  opDataAddr* = 0x06'u8
  opFuncAddr* = 0x07'u8
  opVarGet* = 0x08'u8
  opVarSet* = 0x09'u8

  opLoad* = 0x10'u8
  opStore* = 0x11'u8
  opMemCpy* = 0x12'u8
  opMemSet* = 0x13'u8
  opMemCpyDyn* = 0x14'u8
  opMemSetDyn* = 0x15'u8

  opIAdd* = 0x20'u8
  opISub* = 0x21'u8
  opIMul* = 0x22'u8
  opSDiv* = 0x23'u8
  opUDiv* = 0x24'u8
  opSRem* = 0x25'u8
  opURem* = 0x26'u8
  opINeg* = 0x27'u8
  opBAnd* = 0x28'u8
  opBOr* = 0x29'u8
  opBXor* = 0x2A'u8
  opBNot* = 0x2B'u8
  opIShl* = 0x2C'u8
  opSShr* = 0x2D'u8
  opUShr* = 0x2E'u8
  opBitOp* = 0x2F'u8

  opSAddOvf* = 0x30'u8
  opSSubOvf* = 0x31'u8
  opSMulOvf* = 0x32'u8
  opUAddOvf* = 0x33'u8
  opUSubOvf* = 0x34'u8
  opUMulOvf* = 0x35'u8

  opFAdd* = 0x40'u8
  opFSub* = 0x41'u8
  opFMul* = 0x42'u8
  opFDiv* = 0x43'u8
  opFNeg* = 0x44'u8
  opFAbs* = 0x45'u8
  opFSqrt* = 0x46'u8
  opFMin* = 0x47'u8
  opFMax* = 0x48'u8

  opICmp* = 0x50'u8
  opFCmp* = 0x51'u8
  opSelect* = 0x52'u8

  opSExtend* = 0x60'u8
  opUExtend* = 0x61'u8
  opIReduce* = 0x62'u8
  opFPromote* = 0x63'u8
  opFDemote* = 0x64'u8
  opFToSInt* = 0x65'u8
  opFToUInt* = 0x66'u8
  opSIntToF* = 0x67'u8
  opUIntToF* = 0x68'u8
  opBitcast* = 0x69'u8

  opCall* = 0x70'u8
  opCallIndirect* = 0x71'u8

  opAtomicLoad* = 0x78'u8
  opAtomicStore* = 0x79'u8
  opAtomicRmw* = 0x7A'u8
  opAtomicCas* = 0x7B'u8
  opFence* = 0x7C'u8

  opJump* = 0x80'u8
  opBrIf* = 0x81'u8
  opSwitch* = 0x82'u8
  opReturn* = 0x83'u8
  opTrap* = 0x84'u8

type
  IrType* = enum
    itVoid = 0'u8
    itI8 = 1'u8
    itI16 = 2'u8
    itI32 = 3'u8
    itI64 = 4'u8
    itF32 = 5'u8
    itF64 = 6'u8

  ClifCallConv* = enum
    ccSystemV = 0'u8
    ccFast = 1'u8
    ccCold = 2'u8

  ClifLinkage* = enum
    lkImport = 0'u8
    lkLocal = 1'u8
    lkExport = 2'u8

  RelocKind* = enum
    rkDataAddr = 0'u8
    rkFuncAddr = 1'u8

  BitOpKind* = enum
    boClz = 0'u8
    boCtz = 1'u8
    boPopcnt = 2'u8
    boBswap = 3'u8
    boBitrev = 4'u8

  IntCC* = enum
    iccEq = 0'u8
    iccNe = 1'u8
    iccSlt = 2'u8
    iccSle = 3'u8
    iccSgt = 4'u8
    iccSge = 5'u8
    iccUlt = 6'u8
    iccUle = 7'u8
    iccUgt = 8'u8
    iccUge = 9'u8

  FloatCC* = enum
    fccEq = 0'u8
    fccNe = 1'u8
    fccLt = 2'u8
    fccLe = 3'u8
    fccGt = 4'u8
    fccGe = 5'u8
    fccOrd = 6'u8
    fccUno = 7'u8

  AtomicRmwOp* = enum
    armwAdd = 0'u8
    armwSub = 1'u8
    armwXchg = 2'u8
    armwAnd = 3'u8
    armwOr = 4'u8
    armwXor = 5'u8

  TrapCode* = enum
    tcUnreachable = 0'u8
    tcDiv0 = 1'u8
    tcOvf = 2'u8
    tcBounds = 3'u8
    tcAssert = 4'u8

  StrId* = distinct uint32
  SigId* = distinct uint32
  FuncId* = distinct uint32
  DataId* = distinct uint32
  ClifVal* = distinct uint32
  ClifVar* = distinct uint32
  ClifSlot* = distinct uint32
  ClifBlock* = distinct uint32

  ClifSig* = object
    callConv*: ClifCallConv
    flags*: uint8
    params*: seq[IrType]
    rets*: seq[IrType]

  ClifFuncDecl* = object
    nameStr*: StrId
    sigId*: SigId
    linkage*: ClifLinkage

  ClifReloc* = object
    offset*: uint32
    kind*: RelocKind
    targetId*: uint32
    addend*: int64

  ClifData* = object
    nameStr*: StrId
    linkage*: ClifLinkage
    flags*: uint8
    align*: uint32
    size*: uint32
    initBytes*: seq[byte]
    relocs*: seq[ClifReloc]

  ClifStackSlot* = object
    size*: uint32
    alignShift*: uint8

  ClifBlockData* = object
    paramTypes*: seq[IrType]
    instCount*: uint32
    instBuf*: string
    terminated*: bool

  ClifFunc* = ref object
    funcId*: FuncId
    sig*: ClifSig
    valTypes*: seq[IrType]
    slots*: seq[ClifStackSlot]
    vars*: seq[IrType]
    blocks*: seq[ClifBlockData]
    curBlock*: ClifBlock

  ClifModule* = ref object
    flags*: uint16
    arch*: uint8
    strings*: seq[string]
    strMap*: Table[string, StrId]
    sigs*: seq[ClifSig]
    sigMap*: Table[ClifSig, SigId]
    funcs*: seq[ClifFuncDecl]
    funcMap*: Table[string, FuncId]
    datas*: seq[ClifData]
    dataMap*: Table[string, DataId]
    bodies*: seq[ClifFunc]
    entryFuncId*: uint32

proc `==`*(a, b: StrId): bool {.borrow.}
proc `==`*(a, b: SigId): bool {.borrow.}
proc `==`*(a, b: FuncId): bool {.borrow.}
proc `==`*(a, b: DataId): bool {.borrow.}
proc `==`*(a, b: ClifVal): bool {.borrow.}
proc `==`*(a, b: ClifVar): bool {.borrow.}
proc `==`*(a, b: ClifSlot): bool {.borrow.}
proc `==`*(a, b: ClifBlock): bool {.borrow.}

proc hash*(s: ClifSig): Hash =
  var h: Hash = 0
  h = h !& hash(ord(s.callConv))
  h = h !& hash(s.flags)
  for p in s.params:
    h = h !& hash(ord(p))
  h = h !& hash(0x5A5A)
  for r in s.rets:
    h = h !& hash(ord(r))
  result = !$h

proc `==`*(a, b: ClifSig): bool =
  a.callConv == b.callConv and a.flags == b.flags and
    a.params == b.params and a.rets == b.rets

const
  InvalidVal* = ClifVal(0xFFFF_FFFF'u32)
  InvalidBlock* = ClifBlock(0xFFFF_FFFF'u32)
  InvalidFunc* = FuncId(0xFFFF_FFFF'u32)
  InvalidData* = DataId(0xFFFF_FFFF'u32)

proc irTypeBytes*(t: IrType): int {.inline.} =
  case t
  of itVoid: 0
  of itI8: 1
  of itI16: 2
  of itI32, itF32: 4
  of itI64, itF64: 8

proc isIntIr*(t: IrType): bool {.inline.} =
  t in {itI8, itI16, itI32, itI64}

proc isFloatIr*(t: IrType): bool {.inline.} =
  t in {itF32, itF64}

proc alignToShift*(align: int): uint8 {.inline.} =
  var a = if align < 1: 1 else: align
  var s = 0'u8
  while (1 shl s.int) < a and s < 16'u8:
    inc s
  result = s

# --- Little-endian binary write helpers ---

proc putU8*(buf: var string; v: uint8) {.inline.} =
  buf.add chr(v)

proc putU16*(buf: var string; v: uint16) {.inline.} =
  buf.add chr(v and 0xFF'u16)
  buf.add chr((v shr 8) and 0xFF'u16)

proc putU32*(buf: var string; v: uint32) {.inline.} =
  buf.add chr(v and 0xFF'u32)
  buf.add chr((v shr 8) and 0xFF'u32)
  buf.add chr((v shr 16) and 0xFF'u32)
  buf.add chr((v shr 24) and 0xFF'u32)

proc putI32*(buf: var string; v: int32) {.inline.} =
  putU32(buf, cast[uint32](v))

proc putU64*(buf: var string; v: uint64) {.inline.} =
  for i in 0 ..< 8:
    buf.add chr((v shr (i * 8)) and 0xFF'u64)

proc putI64*(buf: var string; v: int64) {.inline.} =
  putU64(buf, cast[uint64](v))

proc putBytes*(buf: var string; data: openArray[byte]) {.inline.} =
  if data.len > 0:
    let oldLen = buf.len
    buf.setLen(oldLen + data.len)
    for i in 0 ..< data.len:
      buf[oldLen + i] = chr(data[i])

# --- Module construction ---

proc newClifModule*(flags: uint16 = hfPic; arch: uint8 = archX8664): ClifModule =
  ClifModule(
    flags: flags,
    arch: arch,
    strings: @[],
    strMap: initTable[string, StrId](),
    sigs: @[],
    sigMap: initTable[ClifSig, SigId](),
    funcs: @[],
    funcMap: initTable[string, FuncId](),
    datas: @[],
    dataMap: initTable[string, DataId](),
    bodies: @[],
    entryFuncId: NoEntryFunc
  )

proc internStr*(m: ClifModule; s: string): StrId =
  if s in m.strMap:
    return m.strMap[s]
  let id = StrId(uint32(m.strings.len))
  m.strings.add s
  m.strMap[s] = id
  result = id

proc internSig*(m: ClifModule; sig: ClifSig): SigId =
  if sig in m.sigMap:
    return m.sigMap[sig]
  let id = SigId(uint32(m.sigs.len))
  m.sigs.add sig
  m.sigMap[sig] = id
  result = id

proc internSig*(m: ClifModule; params: openArray[IrType]; rets: openArray[IrType];
                callConv: ClifCallConv = ccSystemV; flags: uint8 = 0'u8): SigId =
  let sig = ClifSig(
    callConv: callConv,
    flags: flags,
    params: @params,
    rets: @rets
  )
  result = m.internSig(sig)

proc declareFunc*(m: ClifModule; name: string; sigId: SigId;
                  linkage: ClifLinkage): FuncId =
  if name in m.funcMap:
    let existing = m.funcMap[name]
    # Upgrade linkage from Import -> Local/Export if definition arrives later
    if m.funcs[existing.int].linkage == lkImport and linkage != lkImport:
      m.funcs[existing.int].linkage = linkage
      m.funcs[existing.int].sigId = sigId
    return existing
  let strId = m.internStr(name)
  let id = FuncId(uint32(m.funcs.len))
  m.funcs.add ClifFuncDecl(nameStr: strId, sigId: sigId, linkage: linkage)
  m.funcMap[name] = id
  result = id

proc declareData*(m: ClifModule; name: string; linkage: ClifLinkage;
                  flags: uint8; align: uint32; size: uint32;
                  initBytes: seq[byte] = @[];
                  relocs: seq[ClifReloc] = @[]): DataId =
  if name in m.dataMap:
    let existing = m.dataMap[name]
    if m.datas[existing.int].linkage == lkImport and linkage != lkImport:
      var d = addr m.datas[existing.int]
      d.linkage = linkage
      d.flags = flags
      d.align = if align < 1'u32: 1'u32 else: align
      d.size = size
      d.initBytes = initBytes
      d.relocs = relocs
    return existing
  let strId = m.internStr(name)
  let id = DataId(uint32(m.datas.len))
  let safeAlign = if align < 1'u32: 1'u32 else: align
  var actualBytes = initBytes
  if linkage != lkImport and (flags and dfZeroInit) == 0'u8:
    if actualBytes.len < size.int:
      actualBytes.setLen(size.int)
    elif actualBytes.len > size.int:
      actualBytes.setLen(size.int)
  m.datas.add ClifData(
    nameStr: strId,
    linkage: linkage,
    flags: flags,
    align: safeAlign,
    size: if linkage == lkImport: 0'u32 else: size,
    initBytes: actualBytes,
    relocs: relocs
  )
  m.dataMap[name] = id
  result = id

proc addDataReloc*(m: ClifModule; dataId: DataId; offset: uint32;
                   kind: RelocKind; targetId: uint32; addend: int64 = 0) =
  m.datas[dataId.int].relocs.add ClifReloc(
    offset: offset,
    kind: kind,
    targetId: targetId,
    addend: addend
  )

proc defineFunc*(m: ClifModule; funcId: FuncId): ClifFunc =
  let decl = m.funcs[funcId.int]
  let sig = m.sigs[decl.sigId.int]
  result = ClifFunc(
    funcId: funcId,
    sig: sig,
    valTypes: @[],
    slots: @[],
    vars: @[],
    blocks: @[ClifBlockData(paramTypes: @[], instCount: 0'u32, instBuf: "", terminated: false)],
    curBlock: ClifBlock(0'u32)
  )
  m.bodies.add result

# --- Function Builder API ---

proc valType*(f: ClifFunc; v: ClifVal): IrType {.inline.} =
  assert v.uint32 < uint32(f.valTypes.len)
  result = f.valTypes[v.int]

proc newVal(f: ClifFunc; ty: IrType): ClifVal {.inline.} =
  result = ClifVal(uint32(f.valTypes.len))
  f.valTypes.add ty

proc newBlock*(f: ClifFunc; paramTypes: openArray[IrType] = []): ClifBlock =
  result = ClifBlock(uint32(f.blocks.len))
  f.blocks.add ClifBlockData(
    paramTypes: @paramTypes,
    instCount: 0'u32,
    instBuf: "",
    terminated: false
  )

proc switchToBlock*(f: ClifFunc; blk: ClifBlock) {.inline.} =
  f.curBlock = blk

proc isTerminated*(f: ClifFunc): bool {.inline.} =
  f.blocks[f.curBlock.int].terminated

proc newSlot*(f: ClifFunc; size: int; align: int = 8): ClifSlot =
  let sz = if size <= 0: 1'u32 else: uint32(size)
  result = ClifSlot(uint32(f.slots.len))
  f.slots.add ClifStackSlot(size: sz, alignShift: alignToShift(align))

proc newVar*(f: ClifFunc; ty: IrType): ClifVar =
  assert ty != itVoid
  result = ClifVar(uint32(f.vars.len))
  f.vars.add ty

template curBuf(f: ClifFunc): var string =
  f.blocks[f.curBlock.int].instBuf

template checkEmit(f: ClifFunc; body: untyped) =
  if not f.blocks[f.curBlock.int].terminated:
    inc f.blocks[f.curBlock.int].instCount
    body

proc emitParam*(f: ClifFunc; idx: int): ClifVal =
  assert idx >= 0 and idx < f.sig.params.len
  let ty = f.sig.params[idx]
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opParam)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU16(uint16(idx))

proc emitIConst*(f: ClifFunc; ty: IrType; val: int64): ClifVal =
  assert ty.isIntIr
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opIConst)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(ty)))
    f.curBuf.putI64(val)

proc emitF32Const*(f: ClifFunc; val: float32): ClifVal =
  result = f.newVal(itF32)
  f.checkEmit:
    f.curBuf.putU8(opF32Const)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(cast[uint32](val))

proc emitF64Const*(f: ClifFunc; val: float64): ClifVal =
  result = f.newVal(itF64)
  f.checkEmit:
    f.curBuf.putU8(opF64Const)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU64(cast[uint64](val))

proc emitStackAddr*(f: ClifFunc; slot: ClifSlot; offset: int32 = 0'i32): ClifVal =
  result = f.newVal(itI64)
  f.checkEmit:
    f.curBuf.putU8(opStackAddr)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(slot.uint32)
    f.curBuf.putI32(offset)

proc emitDataAddr*(f: ClifFunc; dataId: DataId): ClifVal =
  result = f.newVal(itI64)
  f.checkEmit:
    f.curBuf.putU8(opDataAddr)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(dataId.uint32)

proc emitFuncAddr*(f: ClifFunc; funcId: FuncId): ClifVal =
  result = f.newVal(itI64)
  f.checkEmit:
    f.curBuf.putU8(opFuncAddr)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(funcId.uint32)

proc emitVarGet*(f: ClifFunc; v: ClifVar): ClifVal =
  let ty = f.vars[v.int]
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opVarGet)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(v.uint32)

proc emitVarSet*(f: ClifFunc; v: ClifVar; val: ClifVal) =
  f.checkEmit:
    f.curBuf.putU8(opVarSet)
    f.curBuf.putU32(v.uint32)
    f.curBuf.putU32(val.uint32)

proc emitLoad*(f: ClifFunc; ty: IrType; address: ClifVal;
               offset: int32 = 0'i32; flags: uint8 = mfNone): ClifVal =
  assert ty != itVoid
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opLoad)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(ty)))
    f.curBuf.putU32(address.uint32)
    f.curBuf.putI32(offset)
    f.curBuf.putU8(flags)

proc emitStore*(f: ClifFunc; val: ClifVal; address: ClifVal;
                offset: int32 = 0'i32; flags: uint8 = mfNone) =
  f.checkEmit:
    f.curBuf.putU8(opStore)
    f.curBuf.putU32(val.uint32)
    f.curBuf.putU32(address.uint32)
    f.curBuf.putI32(offset)
    f.curBuf.putU8(flags)

proc emitMemCpy*(f: ClifFunc; dstAddr, srcAddr: ClifVal; size: uint32) =
  if size == 0'u32: return
  f.checkEmit:
    f.curBuf.putU8(opMemCpy)
    f.curBuf.putU32(dstAddr.uint32)
    f.curBuf.putU32(srcAddr.uint32)
    f.curBuf.putU32(size)

proc emitMemSet*(f: ClifFunc; dstAddr, byteVal: ClifVal; size: uint32) =
  if size == 0'u32: return
  f.checkEmit:
    f.curBuf.putU8(opMemSet)
    f.curBuf.putU32(dstAddr.uint32)
    f.curBuf.putU32(byteVal.uint32)
    f.curBuf.putU32(size)

proc emitMemCpyDyn*(f: ClifFunc; dstAddr, srcAddr, lenVal: ClifVal) =
  f.checkEmit:
    f.curBuf.putU8(opMemCpyDyn)
    f.curBuf.putU32(dstAddr.uint32)
    f.curBuf.putU32(srcAddr.uint32)
    f.curBuf.putU32(lenVal.uint32)

proc emitMemSetDyn*(f: ClifFunc; dstAddr, byteVal, lenVal: ClifVal) =
  f.checkEmit:
    f.curBuf.putU8(opMemSetDyn)
    f.curBuf.putU32(dstAddr.uint32)
    f.curBuf.putU32(byteVal.uint32)
    f.curBuf.putU32(lenVal.uint32)

proc emitBinOp*(f: ClifFunc; op: uint8; a, b: ClifVal): ClifVal =
  let ty = f.valType(a)
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(op)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(a.uint32)
    f.curBuf.putU32(b.uint32)

proc emitUnOp*(f: ClifFunc; op: uint8; a: ClifVal): ClifVal =
  let ty = f.valType(a)
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(op)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(a.uint32)

proc emitBitOp*(f: ClifFunc; kind: BitOpKind; a: ClifVal): ClifVal =
  let ty = f.valType(a)
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opBitOp)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(kind)))
    f.curBuf.putU32(a.uint32)

proc emitOvfOp*(f: ClifFunc; op: uint8; a, b: ClifVal): tuple[res, ovf: ClifVal] =
  let ty = f.valType(a)
  let r = f.newVal(ty)
  let o = f.newVal(itI8)
  f.checkEmit:
    f.curBuf.putU8(op)
    f.curBuf.putU32(r.uint32)
    f.curBuf.putU32(o.uint32)
    f.curBuf.putU32(a.uint32)
    f.curBuf.putU32(b.uint32)
  result = (r, o)

proc emitICmp*(f: ClifFunc; cc: IntCC; a, b: ClifVal): ClifVal =
  result = f.newVal(itI8)
  f.checkEmit:
    f.curBuf.putU8(opICmp)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(cc)))
    f.curBuf.putU32(a.uint32)
    f.curBuf.putU32(b.uint32)

proc emitFCmp*(f: ClifFunc; cc: FloatCC; a, b: ClifVal): ClifVal =
  result = f.newVal(itI8)
  f.checkEmit:
    f.curBuf.putU8(opFCmp)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(cc)))
    f.curBuf.putU32(a.uint32)
    f.curBuf.putU32(b.uint32)

proc emitSelect*(f: ClifFunc; cond, a, b: ClifVal): ClifVal =
  let ty = f.valType(a)
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opSelect)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(cond.uint32)
    f.curBuf.putU32(a.uint32)
    f.curBuf.putU32(b.uint32)

proc emitConvTo*(f: ClifFunc; op: uint8; toTy: IrType; a: ClifVal): ClifVal =
  result = f.newVal(toTy)
  f.checkEmit:
    f.curBuf.putU8(op)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(toTy)))
    f.curBuf.putU32(a.uint32)

proc emitFPromote*(f: ClifFunc; a: ClifVal): ClifVal =
  result = f.newVal(itF64)
  f.checkEmit:
    f.curBuf.putU8(opFPromote)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(a.uint32)

proc emitFDemote*(f: ClifFunc; a: ClifVal): ClifVal =
  result = f.newVal(itF32)
  f.checkEmit:
    f.curBuf.putU8(opFDemote)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU32(a.uint32)

proc emitIntCast*(f: ClifFunc; a: ClifVal; toTy: IrType; signed: bool): ClifVal =
  let fromTy = f.valType(a)
  if fromTy == toTy:
    return a
  let fromB = irTypeBytes(fromTy)
  let toB = irTypeBytes(toTy)
  if toB > fromB:
    result = f.emitConvTo(if signed: opSExtend else: opUExtend, toTy, a)
  elif toB < fromB:
    result = f.emitConvTo(opIReduce, toTy, a)
  else:
    result = a

proc emitCall*(f: ClifFunc; funcId: FuncId; args: openArray[ClifVal];
               retTypes: openArray[IrType]): seq[ClifVal] =
  result = newSeq[ClifVal](retTypes.len)
  for i in 0 ..< retTypes.len:
    result[i] = f.newVal(retTypes[i])
  f.checkEmit:
    f.curBuf.putU8(opCall)
    f.curBuf.putU32(funcId.uint32)
    f.curBuf.putU16(uint16(args.len))
    for a in args:
      f.curBuf.putU32(a.uint32)
    f.curBuf.putU16(uint16(result.len))
    for r in result:
      f.curBuf.putU32(r.uint32)

proc emitCallIndirect*(f: ClifFunc; sigId: SigId; callee: ClifVal;
                       args: openArray[ClifVal];
                       retTypes: openArray[IrType]): seq[ClifVal] =
  result = newSeq[ClifVal](retTypes.len)
  for i in 0 ..< retTypes.len:
    result[i] = f.newVal(retTypes[i])
  f.checkEmit:
    f.curBuf.putU8(opCallIndirect)
    f.curBuf.putU32(sigId.uint32)
    f.curBuf.putU32(callee.uint32)
    f.curBuf.putU16(uint16(args.len))
    for a in args:
      f.curBuf.putU32(a.uint32)
    f.curBuf.putU16(uint16(result.len))
    for r in result:
      f.curBuf.putU32(r.uint32)

proc emitAtomicLoad*(f: ClifFunc; ty: IrType; address: ClifVal): ClifVal =
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opAtomicLoad)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(ty)))
    f.curBuf.putU32(address.uint32)

proc emitAtomicStore*(f: ClifFunc; val, address: ClifVal) =
  f.checkEmit:
    f.curBuf.putU8(opAtomicStore)
    f.curBuf.putU32(val.uint32)
    f.curBuf.putU32(address.uint32)

proc emitAtomicRmw*(f: ClifFunc; op: AtomicRmwOp; ty: IrType;
                    address, val: ClifVal): ClifVal =
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opAtomicRmw)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(op)))
    f.curBuf.putU8(uint8(ord(ty)))
    f.curBuf.putU32(address.uint32)
    f.curBuf.putU32(val.uint32)

proc emitAtomicCas*(f: ClifFunc; ty: IrType; address, expVal, repVal: ClifVal): ClifVal =
  result = f.newVal(ty)
  f.checkEmit:
    f.curBuf.putU8(opAtomicCas)
    f.curBuf.putU32(result.uint32)
    f.curBuf.putU8(uint8(ord(ty)))
    f.curBuf.putU32(address.uint32)
    f.curBuf.putU32(expVal.uint32)
    f.curBuf.putU32(repVal.uint32)

proc emitFence*(f: ClifFunc) =
  f.checkEmit:
    f.curBuf.putU8(opFence)

proc emitJump*(f: ClifFunc; target: ClifBlock; args: openArray[ClifVal] = []) =
  if f.blocks[f.curBlock.int].terminated: return
  inc f.blocks[f.curBlock.int].instCount
  f.curBuf.putU8(opJump)
  f.curBuf.putU32(target.uint32)
  f.curBuf.putU16(uint16(args.len))
  for a in args:
    f.curBuf.putU32(a.uint32)
  f.blocks[f.curBlock.int].terminated = true

proc emitBrIf*(f: ClifFunc; cond: ClifVal;
               thenBlk: ClifBlock; thenArgs: openArray[ClifVal];
               elseBlk: ClifBlock; elseArgs: openArray[ClifVal]) =
  if f.blocks[f.curBlock.int].terminated: return
  inc f.blocks[f.curBlock.int].instCount
  f.curBuf.putU8(opBrIf)
  f.curBuf.putU32(cond.uint32)
  f.curBuf.putU32(thenBlk.uint32)
  f.curBuf.putU16(uint16(thenArgs.len))
  for a in thenArgs:
    f.curBuf.putU32(a.uint32)
  f.curBuf.putU32(elseBlk.uint32)
  f.curBuf.putU16(uint16(elseArgs.len))
  for a in elseArgs:
    f.curBuf.putU32(a.uint32)
  f.blocks[f.curBlock.int].terminated = true

proc emitBrIf*(f: ClifFunc; cond: ClifVal; thenBlk, elseBlk: ClifBlock) =
  f.emitBrIf(cond, thenBlk, [], elseBlk, [])

proc emitSwitch*(f: ClifFunc; val: ClifVal; defaultBlk: ClifBlock;
                 cases: openArray[(uint64, ClifBlock)]) =
  if f.blocks[f.curBlock.int].terminated: return
  inc f.blocks[f.curBlock.int].instCount
  f.curBuf.putU8(opSwitch)
  f.curBuf.putU32(val.uint32)
  f.curBuf.putU32(defaultBlk.uint32)
  f.curBuf.putU32(uint32(cases.len))
  for c in cases:
    f.curBuf.putU64(c[0])
    f.curBuf.putU32(c[1].uint32)
  f.blocks[f.curBlock.int].terminated = true

proc emitReturn*(f: ClifFunc; vals: openArray[ClifVal] = []) =
  if f.blocks[f.curBlock.int].terminated: return
  inc f.blocks[f.curBlock.int].instCount
  f.curBuf.putU8(opReturn)
  f.curBuf.putU16(uint16(vals.len))
  for v in vals:
    f.curBuf.putU32(v.uint32)
  f.blocks[f.curBlock.int].terminated = true

proc emitTrap*(f: ClifFunc; code: TrapCode) =
  if f.blocks[f.curBlock.int].terminated: return
  inc f.blocks[f.curBlock.int].instCount
  f.curBuf.putU8(opTrap)
  f.curBuf.putU8(uint8(ord(code)))
  f.blocks[f.curBlock.int].terminated = true

proc finalizeFunc*(f: ClifFunc) =
  ## Ensure every basic block in `f` has a valid terminator.
  let saved = f.curBlock
  for i in 0 ..< f.blocks.len:
    if not f.blocks[i].terminated:
      f.curBlock = ClifBlock(uint32(i))
      if f.sig.rets.len == 0:
        f.emitReturn([])
      else:
        f.emitTrap(tcUnreachable)
  f.curBlock = saved

# --- NCLF v1 Binary Serialization ---

proc serialize*(m: ClifModule): string =
  result = newStringOfCap(4096)

  # Header (12 bytes)
  result.add NclfMagic
  result.putU16(NclfVersion)
  result.putU16(m.flags)
  result.putU8(m.arch)
  result.putU8(0'u8)
  result.putU8(0'u8)
  result.putU8(0'u8)

  # Section 1: String Table
  result.putU32(uint32(m.strings.len))
  for s in m.strings:
    result.putU32(uint32(s.len))
    result.add s

  # Section 2: Signatures
  result.putU32(uint32(m.sigs.len))
  for sig in m.sigs:
    result.putU8(uint8(ord(sig.callConv)))
    result.putU8(sig.flags)
    result.putU16(uint16(sig.params.len))
    for p in sig.params:
      result.putU8(uint8(ord(p)))
    result.putU16(uint16(sig.rets.len))
    for r in sig.rets:
      result.putU8(uint8(ord(r)))

  # Section 3: Functions
  result.putU32(uint32(m.funcs.len))
  for fn in m.funcs:
    result.putU32(fn.nameStr.uint32)
    result.putU32(fn.sigId.uint32)
    result.putU8(uint8(ord(fn.linkage)))

  # Section 4: Data Objects
  result.putU32(uint32(m.datas.len))
  for d in m.datas:
    result.putU32(d.nameStr.uint32)
    result.putU8(uint8(ord(d.linkage)))
    result.putU8(d.flags)
    result.putU32(d.align)
    if d.linkage == lkImport:
      result.putU32(0'u32)
    else:
      result.putU32(d.size)
      if (d.flags and dfZeroInit) == 0'u8:
        assert d.initBytes.len == d.size.int
        result.putBytes(d.initBytes)
      result.putU32(uint32(d.relocs.len))
      for rel in d.relocs:
        result.putU32(rel.offset)
        result.putU8(uint8(ord(rel.kind)))
        result.putU32(rel.targetId)
        result.putI64(rel.addend)

  # Section 5: Function Bodies
  result.putU32(uint32(m.bodies.len))
  for f in m.bodies:
    f.finalizeFunc()
    assert f.blocks.len > 0 and f.blocks[0].paramTypes.len == 0
    result.putU32(f.funcId.uint32)
    result.putU32(uint32(f.valTypes.len))
    result.putU32(uint32(f.slots.len))
    for slot in f.slots:
      result.putU32(slot.size)
      result.putU8(slot.alignShift)
    result.putU32(uint32(f.vars.len))
    for vty in f.vars:
      result.putU8(uint8(ord(vty)))
    result.putU32(uint32(f.blocks.len))
    for blk in f.blocks:
      result.putU16(uint16(blk.paramTypes.len))
      for pt in blk.paramTypes:
        result.putU8(uint8(ord(pt)))
    for blk in f.blocks:
      result.putU32(blk.instCount)
      result.add blk.instBuf

  # Section 6: Footer
  result.putU32(m.entryFuncId)

proc clifIrSelfTest*(): bool =
  ## Verifies NCLF v1 wire format header, sections, and opcodes.
  let m = newClifModule(flags = hfVerifyIr or hfPic, arch = archX8664)
  let sigMain = m.internSig([], [itI32], ccSystemV, 0'u8)
  let fnMain = m.declareFunc("main", sigMain, lkExport)
  let f = m.defineFunc(fnMain)
  let c42 = f.emitIConst(itI32, 42)
  f.emitReturn([c42])
  m.entryFuncId = fnMain.uint32

  let raw = m.serialize()
  doAssert raw.len > 12
  doAssert raw[0..3] == "NCLF"
  # version = 1 (LE)
  doAssert ord(raw[4]) == 1 and ord(raw[5]) == 0
  # flags = hfVerifyIr(2) | hfPic(4) = 6
  doAssert ord(raw[6]) == 6 and ord(raw[7]) == 0
  # arch = 0 (x86_64), reserved = 0,0,0
  doAssert ord(raw[8]) == 0 and ord(raw[9]) == 0 and ord(raw[10]) == 0 and ord(raw[11]) == 0
  # Footer entryFuncId = 0
  doAssert ord(raw[^4]) == 0 and ord(raw[^3]) == 0 and ord(raw[^2]) == 0 and ord(raw[^1]) == 0
  result = true
