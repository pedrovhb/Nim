#
#
#           The Nim Compiler
#        (c) Copyright 2026 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## System V AMD64 ABI classification, layout/offset helpers, and deterministic
## symbol mangling for the Nim Cranelift backend (`--backend:cranelift`).

import std/[strutils, sets]
import ast, types, options, int128, clifir

type
  AbiKind* = enum
    akVoid       ## zero-size / void / typedesc
    akScalar     ## single register (I8..I64, F32, F64)
    akRegPair    ## <= 16-byte aggregate passed/returned in 1 or 2 SysV regs
    akMemory     ## > 16-byte aggregate, array, or >8B set: pointer param / sret return

  EightByteClass = enum
    ebNoClass
    ebSse
    ebInt
    ebMemory

  TypeLayout* = object
    kind*: AbiKind
    size*: int
    align*: int
    scalarTy*: IrType
    regTypes*: seq[IrType]
    isSigned*: bool
    isFloat*: bool
    isBool*: bool
    isOpenArray*: bool
    isClosure*: bool
    isString*: bool
    isSeq*: bool
    isSetScalar*: bool
    isSetMem*: bool
    isArray*: bool
    isUnknownSize*: bool
    hasMType*: bool
    isSret*: bool

const
  DirectLibcSyms* = toHashSet([
    # Memory & string
    "malloc", "calloc", "realloc", "free",
    "memcpy", "memmove", "memset", "memcmp", "memchr",
    "strlen", "strcmp", "strncmp", "strcpy", "strncpy", "strcat", "strchr", "strrchr", "strstr",
    # Stdio
    "puts", "putchar", "fputc", "putc", "fputs", "fwrite", "fread", "fflush",
    "fopen", "fclose", "freopen", "fdopen", "fgetc", "getc", "ungetc", "fgets",
    "feof", "ferror", "clearerr", "fseek", "ftell", "fseeko", "ftello", "setvbuf",
    "fileno", "remove", "rename", "tmpfile",
    "printf", "fprintf", "sprintf", "snprintf", "vsnprintf", "vfprintf",
    # Stdlib / process / POSIX
    "exit", "abort", "_exit", "atexit", "getenv", "setenv", "unsetenv", "system",
    "strtod", "strtof", "strtol", "strtoll", "strtoul", "strtoull", "atoi", "atol",
    "qsort", "bsearch", "abs", "labs", "llabs",
    "write", "read", "close", "open", "lseek", "isatty", "unlink", "rmdir", "mkdir",
    "getcwd", "chdir", "getpid", "getppid", "getuid", "geteuid", "fork", "waitpid",
    "pipe", "dup", "dup2", "fcntl", "ioctl", "access", "chmod", "chown",
    "usleep", "sleep", "nanosleep", "clock_gettime", "gettimeofday", "time", "clock",
    "strerror", "perror", "signal", "raise", "kill", "sysconf", "mmap", "munmap",
    "posix_memalign", "aligned_alloc",
    # Math (libm)
    "sin", "cos", "tan", "asin", "acos", "atan", "atan2",
    "sinh", "cosh", "tanh", "asinh", "acosh", "atanh",
    "sinf", "cosf", "tanf", "asinf", "acosf", "atanf", "atan2f",
    "sqrt", "sqrtf", "cbrt", "hypot", "pow", "powf",
    "exp", "expf", "exp2", "expm1", "log", "logf", "log10", "log10f", "log2", "log1p",
    "floor", "floorf", "ceil", "ceilf", "trunc", "truncf", "round", "roundf", "rint",
    "fmod", "fmodf", "remainder", "ldexp", "frexp", "modf", "fabs", "fabsf", "copysign",
    "fma", "fmin", "fmax",
    # Dynamic linker & pthreads
    "dlopen", "dlsym", "dlclose", "dlerror",
    "pthread_mutex_init", "pthread_mutex_destroy", "pthread_mutex_lock",
    "pthread_mutex_trylock", "pthread_mutex_unlock",
    "pthread_cond_init", "pthread_cond_destroy", "pthread_cond_wait",
    "pthread_cond_signal", "pthread_cond_broadcast",
    "pthread_once", "pthread_self", "pthread_create", "pthread_join",
    "pthread_key_create", "pthread_key_delete", "pthread_getspecific", "pthread_setspecific"
  ])

proc alignUp*(x, a: int): int {.inline.} =
  if a <= 1: return x
  let mask = a - 1
  result = (x + mask) and (not mask)

proc intIrForSize*(sz: int): IrType {.inline.} =
  case sz
  of 1: itI8
  of 2: itI16
  of 3..4: itI32
  else: itI64

proc hasMTypeField*(t: PType): bool =
  if t == nil: return false
  let base = t.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
  if base.kind != tyObject: return false
  if base.baseClass != nil:
    return hasMTypeField(base.baseClass.skipTypes(skipPtrs))
  if tfFinal in base.flags:
    return false
  if base.sym != nil and sfPure in base.sym.flags:
    return false
  if tfInheritable in base.flags:
    return true
  if base.sym != nil and base.sym.name.s == "RootObj":
    return true
  result = false

proc mergeClass(a, b: EightByteClass): EightByteClass {.inline.} =
  if a == b: return a
  if a == ebNoClass: return b
  if b == ebNoClass: return a
  if a == ebMemory or b == ebMemory: return ebMemory
  if a == ebInt or b == ebInt: return ebInt
  result = ebSse

proc classifyEightBytes(conf: ConfigRef; t: PType; baseOff: int;
                        eb: var array[2, EightByteClass];
                        f32Count: var array[2, int]) =
  if t == nil: return
  let s = t.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
  case s.kind
  of tyNone, tyEmpty, tyVoid, tyTypeDesc, tyStatic:
    discard
  of tyBool, tyChar, tyInt..tyInt64, tyUInt..tyUInt64, tyEnum,
     tyPtr, tyRef, tyPointer, tyCstring, tyVar, tyLent, tyNil:
    let idx = baseOff div 8
    if idx in 0..1:
      eb[idx] = mergeClass(eb[idx], ebInt)
    else:
      eb[0] = ebMemory
  of tyFloat32:
    let idx = baseOff div 8
    if idx in 0..1:
      eb[idx] = mergeClass(eb[idx], ebSse)
      inc f32Count[idx]
    else:
      eb[0] = ebMemory
  of tyFloat, tyFloat64:
    let idx = baseOff div 8
    if idx in 0..1:
      eb[idx] = mergeClass(eb[idx], ebSse)
      f32Count[idx] += 2 # mark 64-bit SSE occupancy
    else:
      eb[0] = ebMemory
  of tyProc:
    if s.callConv == ccClosure:
      let i0 = baseOff div 8
      let i1 = (baseOff + 8) div 8
      if i0 in 0..1: eb[i0] = mergeClass(eb[i0], ebInt)
      if i1 in 0..1: eb[i1] = mergeClass(eb[i1], ebInt)
    else:
      let idx = baseOff div 8
      if idx in 0..1: eb[idx] = mergeClass(eb[idx], ebInt)
  of tyString, tySequence, tyOpenArray, tyVarargs:
    let i0 = baseOff div 8
    let i1 = (baseOff + 8) div 8
    if i0 in 0..1: eb[i0] = mergeClass(eb[i0], ebInt)
    if i1 in 0..1: eb[i1] = mergeClass(eb[i1], ebInt)
  of tySet:
    computeSizeAlign(conf, s)
    let sz = s.size.int
    if sz <= 0 or sz > 16:
      eb[0] = ebMemory
    else:
      for b in 0 ..< sz:
        let idx = (baseOff + b) div 8
        if idx in 0..1: eb[idx] = mergeClass(eb[idx], ebInt)
  of tyArray:
    computeSizeAlign(conf, s)
    let elem = s.elementType
    computeSizeAlign(conf, elem)
    let esz = elem.size.int
    let cnt = toInt64(lengthOrd(conf, s.indexType)).int
    if esz <= 0 or cnt <= 0 or esz * cnt > 16:
      eb[0] = ebMemory
    else:
      for i in 0 ..< cnt:
        classifyEightBytes(conf, elem, baseOff + i * esz, eb, f32Count)
  of tyTuple:
    computeSizeAlign(conf, s)
    var off = 0
    for child in s.kids:
      computeSizeAlign(conf, child)
      let al = max(1, child.align.int)
      off = alignUp(off, al)
      classifyEightBytes(conf, child, baseOff + off, eb, f32Count)
      off += max(0, child.size.int)
  of tyObject:
    computeSizeAlign(conf, s)
    if tfPacked in s.flags:
      eb[0] = ebMemory
      return
    if s.baseClass != nil:
      classifyEightBytes(conf, s.baseClass.skipTypes(skipPtrs), baseOff, eb, f32Count)
    elif hasMTypeField(s):
      let idx = baseOff div 8
      if idx in 0..1: eb[idx] = mergeClass(eb[idx], ebInt)
    proc walkRec(conf: ConfigRef; n: PNode; baseOff: int;
                 eb: var array[2, EightByteClass];
                 f32Count: var array[2, int]) =
      if n == nil: return
      case n.kind
      of nkRecList:
        for child in n:
          walkRec(conf, child, baseOff, eb, f32Count)
      of nkRecCase:
        if n.len > 0:
          walkRec(conf, n[0], baseOff, eb, f32Count)
        for i in 1 ..< n.len:
          let br = n[i]
          if br.len > 0:
            walkRec(conf, br[^1], baseOff, eb, f32Count)
      of nkSym:
        let f = n.sym
        if f.offset >= 0:
          classifyEightBytes(conf, f.typ, baseOff + f.offset, eb, f32Count)
      else:
        discard
    walkRec(conf, s.n, baseOff, eb, f32Count)
  else:
    eb[0] = ebMemory

proc classifyType*(conf: ConfigRef; t: PType): TypeLayout =
  if t == nil:
    return TypeLayout(kind: akVoid, size: 0, align: 1, scalarTy: itVoid)
  let s = t.skipTypes(abstractInst + {tyRange, tyOwned, tySink, tyStatic})
  case s.kind
  of tyNone, tyEmpty, tyVoid, tyTypeDesc, tyStatic, tyUntyped, tyTyped, tyError:
    return TypeLayout(kind: akVoid, size: 0, align: 1, scalarTy: itVoid)
  of tyBool:
    return TypeLayout(kind: akScalar, size: 1, align: 1, scalarTy: itI8,
                      regTypes: @[itI8], isBool: true)
  of tyChar, tyUInt8:
    return TypeLayout(kind: akScalar, size: 1, align: 1, scalarTy: itI8,
                      regTypes: @[itI8])
  of tyInt8:
    return TypeLayout(kind: akScalar, size: 1, align: 1, scalarTy: itI8,
                      regTypes: @[itI8], isSigned: true)
  of tyInt16:
    return TypeLayout(kind: akScalar, size: 2, align: 2, scalarTy: itI16,
                      regTypes: @[itI16], isSigned: true)
  of tyUInt16:
    return TypeLayout(kind: akScalar, size: 2, align: 2, scalarTy: itI16,
                      regTypes: @[itI16])
  of tyInt32:
    return TypeLayout(kind: akScalar, size: 4, align: 4, scalarTy: itI32,
                      regTypes: @[itI32], isSigned: true)
  of tyUInt32:
    return TypeLayout(kind: akScalar, size: 4, align: 4, scalarTy: itI32,
                      regTypes: @[itI32])
  of tyInt, tyInt64:
    return TypeLayout(kind: akScalar, size: 8, align: 8, scalarTy: itI64,
                      regTypes: @[itI64], isSigned: true)
  of tyUInt, tyUInt64:
    return TypeLayout(kind: akScalar, size: 8, align: 8, scalarTy: itI64,
                      regTypes: @[itI64])
  of tyFloat32:
    return TypeLayout(kind: akScalar, size: 4, align: 4, scalarTy: itF32,
                      regTypes: @[itF32], isFloat: true)
  of tyFloat, tyFloat64:
    return TypeLayout(kind: akScalar, size: 8, align: 8, scalarTy: itF64,
                      regTypes: @[itF64], isFloat: true)
  of tyEnum:
    computeSizeAlign(conf, s)
    let sz = if s.size > 0: s.size.int else: 4
    let ty = intIrForSize(sz)
    let signed = firstOrd(conf, s) < Zero
    return TypeLayout(kind: akScalar, size: sz, align: sz, scalarTy: ty,
                      regTypes: @[ty], isSigned: signed)
  of tyVar, tyLent:
    let inner = s.elementType.skipTypes(abstractInst + {tyRange, tyOwned, tySink})
    if inner.kind in {tyOpenArray, tyVarargs}:
      return TypeLayout(kind: akRegPair, size: 16, align: 8, scalarTy: itVoid,
                        regTypes: @[itI64, itI64], isOpenArray: true)
    return TypeLayout(kind: akScalar, size: 8, align: 8, scalarTy: itI64,
                      regTypes: @[itI64])
  of tyPtr, tyRef, tyPointer, tyCstring, tyNil, tyUncheckedArray:
    return TypeLayout(kind: akScalar, size: 8, align: 8, scalarTy: itI64,
                      regTypes: @[itI64])
  of tyProc:
    if s.callConv == ccClosure:
      return TypeLayout(kind: akRegPair, size: 16, align: 8, scalarTy: itVoid,
                        regTypes: @[itI64, itI64], isClosure: true)
    else:
      return TypeLayout(kind: akScalar, size: 8, align: 8, scalarTy: itI64,
                        regTypes: @[itI64])
  of tyString:
    return TypeLayout(kind: akRegPair, size: 16, align: 8, scalarTy: itVoid,
                      regTypes: @[itI64, itI64], isString: true)
  of tySequence:
    return TypeLayout(kind: akRegPair, size: 16, align: 8, scalarTy: itVoid,
                      regTypes: @[itI64, itI64], isSeq: true)
  of tyOpenArray, tyVarargs:
    return TypeLayout(kind: akRegPair, size: 16, align: 8, scalarTy: itVoid,
                      regTypes: @[itI64, itI64], isOpenArray: true)
  of tySet:
    computeSizeAlign(conf, s)
    let sz = if s.size > 0: s.size.int else: 8
    let al = if s.align > 0: s.align.int else: 1
    if sz in {1, 2, 4, 8}:
      let ty = intIrForSize(sz)
      return TypeLayout(kind: akScalar, size: sz, align: al, scalarTy: ty,
                        regTypes: @[ty], isSetScalar: true)
    else:
      return TypeLayout(kind: akMemory, size: sz, align: al, scalarTy: itVoid,
                        isSetMem: true, isSret: true)
  of tyArray:
    computeSizeAlign(conf, s)
    var sz = s.size.int
    var al = s.align.int
    if sz < 0:
      let elemL = classifyType(conf, s.elementType)
      let cnt = max(1, toInt64(lengthOrd(conf, s.indexType)).int)
      sz = cnt * max(1, elemL.size)
      al = max(1, elemL.align)
    if al < 1: al = 1
    return TypeLayout(kind: akMemory, size: sz, align: al, scalarTy: itVoid,
                      isArray: true, isSret: true)
  of tyTuple, tyObject:
    computeSizeAlign(conf, s)
    if s.size < 0:
      # Incomplete/importc opaque struct
      return TypeLayout(kind: akMemory, size: 8, align: 8, scalarTy: itVoid,
                        isUnknownSize: true, hasMType: hasMTypeField(s), isSret: true)
    let sz = max(1, s.size.int)
    let al = max(1, s.align.int)
    let mtype = hasMTypeField(s)
    if sz > 16:
      return TypeLayout(kind: akMemory, size: sz, align: al, scalarTy: itVoid,
                        hasMType: mtype, isSret: true)
    var eb = [ebNoClass, ebNoClass]
    var f32c = [0, 0]
    classifyEightBytes(conf, s, 0, eb, f32c)
    if eb[0] == ebMemory or eb[1] == ebMemory:
      return TypeLayout(kind: akMemory, size: sz, align: al, scalarTy: itVoid,
                        hasMType: mtype, isSret: true)
    var regs: seq[IrType] = @[]
    let numEb = if sz > 8: 2 else: 1
    for i in 0 ..< numEb:
      let rem = min(8, sz - i * 8)
      case eb[i]
      of ebSse:
        if rem <= 4 and f32c[i] == 1:
          regs.add itF32
        else:
          regs.add itF64
      of ebInt, ebNoClass:
        regs.add intIrForSize(rem)
      of ebMemory:
        return TypeLayout(kind: akMemory, size: sz, align: al, scalarTy: itVoid,
                          hasMType: mtype, isSret: true)
    return TypeLayout(kind: akRegPair, size: sz, align: al, scalarTy: itVoid,
                      regTypes: regs, hasMType: mtype, isSret: false)
  else:
    computeSizeAlign(conf, s)
    let sz = if s.size > 0: s.size.int else: 8
    let al = if s.align > 0: s.align.int else: 8
    return TypeLayout(kind: akMemory, size: sz, align: al, scalarTy: itVoid,
                      isUnknownSize: s.size < 0, isSret: true)

proc getFieldOffset*(conf: ConfigRef; objTyp: PType; fieldSym: PSym): int =
  let s = objTyp.skipTypes(abstractPtrs + abstractInst + {tyRange, tyOwned, tySink})
  computeSizeAlign(conf, s)
  if fieldSym != nil and fieldSym.offset >= 0:
    return fieldSym.offset
  # Fallback walk by field name across object hierarchy
  if fieldSym != nil and s.kind == tyObject:
    var cur = s
    while cur != nil:
      computeSizeAlign(conf, cur)
      proc findInRec(n: PNode; name: string): int =
        if n == nil: return -1
        case n.kind
        of nkSym:
          if n.sym.name.s == name: return n.sym.offset
          return -1
        of nkRecList:
          for c in n:
            let r = findInRec(c, name)
            if r >= 0: return r
          return -1
        of nkRecCase:
          let r0 = findInRec(n[0], name)
          if r0 >= 0: return r0
          for i in 1 ..< n.len:
            let r = findInRec(n[i][^1], name)
            if r >= 0: return r
          return -1
        else:
          return -1
      let off = findInRec(cur.n, fieldSym.name.s)
      if off >= 0: return off
      if cur.baseClass == nil: break
      cur = cur.baseClass.skipTypes(skipPtrs)
  result = 0

proc getFieldOffsetByName*(conf: ConfigRef; objTyp: PType; name: string): int =
  let s = objTyp.skipTypes(abstractPtrs + abstractInst + {tyRange, tyOwned, tySink})
  if s.kind != tyObject: return -1
  var cur = s
  while cur != nil:
    computeSizeAlign(conf, cur)
    proc findInRec(n: PNode; target: string): int =
      if n == nil: return -1
      case n.kind
      of nkSym:
        if n.sym.name.s == target: return n.sym.offset
        return -1
      of nkRecList:
        for c in n:
          let r = findInRec(c, target)
          if r >= 0: return r
        return -1
      of nkRecCase:
        let r0 = findInRec(n[0], target)
        if r0 >= 0: return r0
        for i in 1 ..< n.len:
          let r = findInRec(n[i][^1], target)
          if r >= 0: return r
        return -1
      else:
        return -1
    let off = findInRec(cur.n, name)
    if off >= 0: return off
    if cur.baseClass == nil: break
    cur = cur.baseClass.skipTypes(skipPtrs)
  result = -1

proc getTupleFieldOffset*(conf: ConfigRef; tupTyp: PType; idx: int): int =
  let s = tupTyp.skipTypes(abstractPtrs + abstractInst + {tyRange, tyOwned, tySink})
  computeSizeAlign(conf, s)
  if s.n != nil and idx >= 0 and idx < s.n.len and s.n[idx].kind == nkSym and
     s.n[idx].sym.offset >= 0:
    return s.n[idx].sym.offset
  var off = 0
  for i in 0 ..< min(idx, s.kidsLen):
    computeSizeAlign(conf, s[i])
    let al = max(1, s[i].align.int)
    off = alignUp(off, al)
    off += max(0, s[i].size.int)
  if idx < s.kidsLen:
    computeSizeAlign(conf, s[idx])
    off = alignUp(off, max(1, s[idx].align.int))
  result = off

proc seqDataOffset*(conf: ConfigRef; elemTyp: PType): int =
  let el = classifyType(conf, elemTyp)
  result = alignUp(8, max(1, el.align))

proc buildProcSig*(conf: ConfigRef; m: ClifModule; procTyp: PType;
                   isClosureDef: bool = false;
                   extraArgTys: openArray[PType] = []): tuple[
                     sigId: SigId, sig: ClifSig,
                     retLayout: TypeLayout,
                     paramLayouts: seq[TypeLayout],
                     hasSret: bool, hasEnv: bool] =
  let pt = procTyp.skipTypes(abstractInst)
  let retTyp = if pt.kind == tyProc: pt.returnType else: nil
  let retL = classifyType(conf, retTyp)
  var params: seq[IrType] = @[]
  var rets: seq[IrType] = @[]
  var flags = 0'u8
  var hasSret = false

  if retL.kind == akMemory:
    flags = flags or sfHasSret
    hasSret = true
    params.add itI64 # hidden sret pointer at param 0
  elif retL.kind == akScalar:
    rets.add retL.scalarTy
  elif retL.kind == akRegPair:
    for r in retL.regTypes:
      rets.add r

  var pLayouts: seq[TypeLayout] = @[]
  if pt.kind == tyProc:
    for _, argTyp in pt.paramTypes:
      let al = classifyType(conf, argTyp)
      pLayouts.add al
      case al.kind
      of akVoid:
        discard
      of akScalar:
        params.add al.scalarTy
      of akRegPair:
        if al.isOpenArray:
          params.add itI64 # data ptr
          params.add itI64 # len
        else:
          for r in al.regTypes:
            params.add r
      of akMemory:
        params.add itI64 # pointer to caller copy / value

  # Varargs extra arguments at call sites
  for et in extraArgTys:
    let al = classifyType(conf, et)
    pLayouts.add al
    case al.kind
    of akVoid: discard
    of akScalar: params.add al.scalarTy
    of akRegPair:
      for r in al.regTypes: params.add r
    of akMemory:
      params.add itI64

  let hasEnv = isClosureDef or (pt.kind == tyProc and pt.callConv == ccClosure)
  if hasEnv:
    params.add itI64 # hidden closure env pointer as last argument

  let sig = ClifSig(
    callConv: ccSystemV,
    flags: flags,
    params: params,
    rets: rets
  )
  let sid = m.internSig(sig)
  result = (sid, sig, retL, pLayouts, hasSret, hasEnv)

proc rawExternName*(s: PSym): string =
  ## Extract the raw external name for importc/exportc/compilerproc symbols.
  if s.loc.snippet.len > 0:
    result = s.loc.snippet
  else:
    result = s.name.s

proc isPatternImportc*(name: string): bool =
  ## True if an importc string is a C pattern/macro expression rather than a plain symbol.
  if name.len == 0: return true
  for ch in name:
    if ch in {'#', '(', ')', ' ', '*', '&', '-', '>', '.', '[', ']', '@', '$', ';', '=', '+', '/', '!'}:
      return true
  result = false

proc sanitizeIdent(s: string): string =
  result = newStringOfCap(s.len + 4)
  for ch in s:
    if ch in {'a'..'z', 'A'..'Z', '0'..'9', '_'}:
      result.add ch
    else:
      result.add '_'
      result.add toHex(ord(ch), 2)
  if result.len == 0:
    result = "anon"

proc mangleSym*(conf: ConfigRef; s: PSym): string =
  ## Deterministic, collision-free symbol mangling preserving exact C/export names.
  if s == nil: return "__nim_anon"
  if {sfImportc, sfExportc} * s.flags != {}:
    let ext = rawExternName(s)
    if not isPatternImportc(ext):
      return ext
  if sfCompilerProc in s.flags and s.loc.snippet.len > 0 and not isPatternImportc(s.loc.snippet):
    return s.loc.snippet
  let base = sanitizeIdent(s.name.s)
  var modSym = s.owner
  while modSym != nil and modSym.kind != skModule:
    modSym = modSym.owner
  let modName = if modSym != nil: sanitizeIdent(modSym.name.s) else: "m"
  result = "nim_" & modName & "_" & base & "_" & $s.id

proc needsCShimProc*(conf: ConfigRef; s: PSym): bool =
  ## True when an `{.importc.}` proc should be accessed via an auto-generated
  ## C shim wrapper rather than direct symbol linking.
  if s == nil or sfImportc notin s.flags: return false
  let ext = rawExternName(s)
  if isPatternImportc(ext): return true
  if s.typ != nil and s.typ.kind == tyProc:
    if tfVarargs in s.typ.flags:
      # Direct varargs calls (e.g. fprintf/snprintf) are safer via shim unless
      # exact ABI matches; route non-fixed varargs or header macros via shim.
      return true
    let retL = classifyType(conf, s.typ.returnType)
    if retL.isUnknownSize: return true
    for _, argTyp in s.typ.paramTypes:
      let pl = classifyType(conf, argTyp)
      if pl.isUnknownSize or (pl.kind == akMemory and not pl.isArray):
        # System V passes >16B structs by value on stack, whereas internal
        # convention passes by pointer — shim bridges cleanly!
        return true
  if ext in DirectLibcSyms:
    return false
  # Any other `{.header.}` importc proc may be a C macro or inline function
  if lfHeader in s.loc.flags or s.annex != nil:
    return true
  result = false

proc needsCShimVar*(conf: ConfigRef; s: PSym): bool =
  ## True when an `{.importc.}` variable/const (like `stdout`, `stderr`, `stdin`,
  ## `errno`, `FIOCLEX`, `EINTR`, `O_RDONLY`, `_IOFBF`) might be a C macro or
  ## header constant rather than a plain linkable data symbol.
  if s == nil or sfImportc notin s.flags: return false
  let ext = rawExternName(s)
  if isPatternImportc(ext): return true
  if ext in ["stdout", "stderr", "stdin", "errno", "EINTR", "EAGAIN", "EWOULDBLOCK",
             "_IOFBF", "_IONBF", "_IOLBF", "FIOCLEX", "FIONCLEX", "SEEK_SET",
             "SEEK_CUR", "SEEK_END", "EOF", "BUFSIZ", "EXIT_SUCCESS", "EXIT_FAILURE"]:
    return true
  if lfHeader in s.loc.flags or s.annex != nil or lfNoDecl in s.loc.flags:
    return true
  result = false
