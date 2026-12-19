#
#
#           The Nim Compiler
#        (c) Copyright 2026 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## The FFI of the VM (`--experimental:compiletimeFFI`). The VM keeps its
## values in host memory that is laid out like C lays it out, so a foreign
## call only has to point libffi at the argument slots: no packing or
## unpacking of values is required.

import ast, types, options, msgs, lineinfos, vmlayout, vmmem
from std/os import getAppFilename
import libffi/libffi

import std/[tables, dynlib, hashes]

when defined(windows):
  const libcDll = "msvcrt.dll"
elif defined(linux):
  const libcDll = "libc.so(.6|.5|)"
elif defined(openbsd):
  const libcDll = "/usr/lib/libc.so(.95.1|)"
elif defined(bsd):
  const libcDll = "/lib/libc.so.7"
elif defined(osx):
  const libcDll = "/usr/lib/libSystem.dylib"
else:
  {.error: "`libcDll` not implemented on this platform".}

when defined(windows):
  const ffiDll = "libffi-(8|7).dll"
elif defined(osx):
  const ffiDll = "libffi.dylib"
else:
  const ffiDll = "libffi.so(.8|.7|)"

type
  FfiClosureHandler* = proc (cif: ptr TCif; ret: pointer;
                             args: ptr UncheckedArray[pointer];
                             userData: pointer) {.cdecl.}

proc prepCif(cif: ptr TCif; abi: TABI; nargs: cuint;
             rtype: ptr Type; atypes: ptr ptr Type): Status {.cdecl,
  importc: "ffi_prep_cif", dynlib: ffiDll.}

proc prepCifVar(cif: var TCif; abi: TABI; nfixedargs, ntotalargs: cuint;
                rtype: ptr Type; atypes: ParamList): Status {.cdecl,
  importc: "ffi_prep_cif_var", dynlib: ffiDll.}

proc ffiClosureAlloc(size: csize_t; code: ptr pointer): pointer {.cdecl,
  importc: "ffi_closure_alloc", dynlib: ffiDll.}

proc ffiClosureFree(closure: pointer) {.cdecl,
  importc: "ffi_closure_free", dynlib: ffiDll.}

proc ffiPrepClosureLoc(closure: pointer; cif: ptr TCif;
                       fun: FfiClosureHandler; userData: pointer;
                       codeloc: pointer): Status {.cdecl,
  importc: "ffi_prep_closure_loc", dynlib: ffiDll.}

const
  FfiClosureAllocSize = csize_t(max(sizeof(libffi.Closure), 128))

type
  FfiCallbackSig* = object
    abi*: TABI
    params*: seq[MemKind]
    ret*: MemKind      ## mkBlock for `void`
    hasResult*: bool

  FfiCallbackInvoker* = proc (ctx: pointer; prc: PSym; sig: ptr FfiCallbackSig;
                              ret: pointer; args: ptr UncheckedArray[pointer]) {.nimcall.}

  FfiCallbackResolver* = proc (ctx: pointer; fnAddr: Address; sig: FfiCallbackSig;
                               info: TLineInfo): pointer {.nimcall.}

  FfiClosureKey = object
    procId: ItemId
    abi: TABI
    hasResult: bool
    ret: MemKind
    params: seq[MemKind]

  FfiClosureEntryObj = object
    ctx: pointer
    prc: PSym
    invoker: FfiCallbackInvoker
    sig: FfiCallbackSig
    cif: TCif
    argTypes: seq[ptr libffi.Type]
    closure: pointer
    codePtr: pointer

  FfiClosureEntry = ref FfiClosureEntryObj

  FfiClosurePool* = object
    entries: Table[FfiClosureKey, FfiClosureEntry]

  FfiArg* = object
    kind*: MemKind
    isString*: bool  ## a Nim string passed to a C vararg: pass its data
    callbackIdx*: int ## index into `FfiSite.callbacks`, or -1 if not a callback
    offset*: int     ## byte offset of the argument in the call area

  FfiSite* = ref object
    ## a call of an imported proc
    fn*: pointer
    abi: TABI
    args*: seq[FfiArg]
    callbacks*: seq[FfiCallbackSig]
    fixedArgs*: int  ## < args.len for a call of a C varargs proc
    ret*: MemKind    ## mkBlock for `void`
    hasResult*: bool

proc hash(k: FfiClosureKey): Hash =
  var h: Hash = 0
  h = h !& hash(k.procId)
  h = h !& hash(ord(k.abi))
  h = h !& hash(k.hasResult)
  h = h !& hash(ord(k.ret))
  for p in k.params:
    h = h !& hash(ord(p))
  result = !$h

proc len*(pool: FfiClosurePool): int {.inline.} =
  pool.entries.len

proc dispose*(pool: var FfiClosurePool) =
  ## Releases all libffi closures allocated in `pool` and clears its cache.
  ## Safe to call repeatedly.
  for entry in pool.entries.values:
    if entry != nil and entry.closure != nil:
      ffiClosureFree(entry.closure)
      entry.closure = nil
      entry.codePtr = nil
  pool.entries.clear()

proc `=copy`*(dest: var FfiClosurePool; src: FfiClosurePool) {.error.}

proc `=destroy`*(pool: var FfiClosurePool) =
  for entry in pool.entries.values:
    if entry != nil and entry.closure != nil:
      ffiClosureFree(entry.closure)
      entry.closure = nil
      entry.codePtr = nil
  when defined(gcDestructors):
    `=destroy`(pool.entries)

var
  gDllCache = initTable[string, LibHandle]()

when defined(windows):
  var gExeHandle = loadLib(getAppFilename())
else:
  var gExeHandle = loadLib()

proc getDll(conf: ConfigRef; dll: string; info: TLineInfo): LibHandle =
  result = gDllCache.getOrDefault(dll)
  if result != nil: return
  var libs: seq[string] = @[]
  libCandidates(dll, libs)
  for c in libs:
    result = loadLib(c)
    if not result.isNil: break
  if result.isNil:
    globalError(conf, info, "cannot load: " & dll)
  gDllCache[dll] = result

when defined(musl):
  var nativeErrno {.importc: "errno", header: "<errno.h>".}: cint

proc importcSymbol*(conf: ConfigRef; sym: PSym): pointer =
  ## the host address of the imported proc or variable `sym`.
  let name = sym.cname
  var libPathMsg = ""
  let lib = sym.annex
  if lib != nil and lib.path.kind notin {nkStrLit..nkTripleStrLit}:
    globalError(conf, sym.info, "dynlib needs to be a string lit")
  result = nil
  if (lib.isNil or lib.kind == libHeader) and not gExeHandle.isNil:
    libPathMsg = "current exe: " & getAppFilename() & " nor libc: " & libcDll
    # first try this exe itself:
    result = gExeHandle.symAddr(name.cstring)
    # then try libc:
    if result.isNil:
      result = getDll(conf, libcDll, sym.info).symAddr(name.cstring)
  elif not lib.isNil:
    let dll = if lib.kind == libHeader: libcDll else: lib.path.strVal
    libPathMsg = dll
    result = getDll(conf, dll, sym.info).symAddr(name.cstring)
  when defined(musl):
    if result.isNil and name == "errno" and sym.kind == skVar and
        (lib.isNil or lib.kind == libHeader):
      result = addr nativeErrno
  if result.isNil:
    globalError(conf, sym.info, "cannot import symbol: " & name & " from " & libPathMsg)

proc mapCallConv(conf: ConfigRef; cc: TCallingConvention; info: TLineInfo): TABI =
  case cc
  of ccNimCall, ccCDecl: result = DEFAULT_ABI
  of ccStdCall: result = when defined(windows) and defined(x86): STDCALL else: DEFAULT_ABI
  else:
    result = default(TABI)
    globalError(conf, info, "cannot map calling convention to FFI")

proc mapCallbackCallConv(conf: ConfigRef; t: PType; info: TLineInfo): TABI =
  case t.callConv
  of ccCDecl: result = DEFAULT_ABI
  of ccStdCall: result = when defined(windows) and defined(x86): STDCALL else: DEFAULT_ABI
  of ccClosure:
    result = default(TABI)
    globalError(conf, info,
      "cannot pass a closure proc to a foreign proc at compile time: " & typeToString(t))
  else:
    result = default(TABI)
    globalError(conf, info,
      "cannot pass a proc with calling convention '" & $t.callConv &
      "' to a foreign proc at compile time; use {.cdecl.} or {.stdcall.}: " & typeToString(t))

proc ffiCallbackType(conf: ConfigRef; t: PType; info: TLineInfo; what: string): MemKind =
  let t = t.skipTypes(abstractInst+{tySink})
  if t.kind == tyProc:
    globalError(conf, info, "cannot map FFI callback " & what & " type: " & typeToString(t))
    return mkBlock
  result = memKind(conf, t)
  if result in {mkBlock, mkNode}:
    globalError(conf, info, "cannot map FFI callback " & what & " type: " & typeToString(t))

proc ffiCallbackSig*(conf: ConfigRef; t: PType; info: TLineInfo): FfiCallbackSig =
  result = default(FfiCallbackSig)
  let t = t.skipTypes(abstractInst+{tySink})
  if tfVarargs in t.flags:
    globalError(conf, info,
      "cannot pass a varargs proc to a foreign proc at compile time: " & typeToString(t))
  result.abi = mapCallbackCallConv(conf, t, info)
  for i in FirstParamAt..<t.signatureLen:
    result.params.add ffiCallbackType(conf, t[i], info, "parameter")
  let ret = t.returnType
  if ret != nil and not isEmptyType(ret):
    result.hasResult = true
    result.ret = ffiCallbackType(conf, ret, info, "return")
  else:
    result.hasResult = false
    result.ret = mkBlock

proc ffiArgKind*(conf: ConfigRef; t: PType; callbacks: var seq[FfiCallbackSig];
                 info: TLineInfo): FfiArg =
  ## how a value of type `t` is passed to a foreign proc.
  let t = t.skipTypes(abstractInst+{tySink})
  case t.kind
  of tyString:
    result = FfiArg(kind: mkPtr, isString: true, callbackIdx: -1)
  of tyProc:
    let cbIdx = callbacks.len
    callbacks.add ffiCallbackSig(conf, t, info)
    result = FfiArg(kind: mkPtr, callbackIdx: cbIdx)
  else:
    result = FfiArg(kind: memKind(conf, t), callbackIdx: -1)
    if result.kind in {mkBlock, mkNode}:
      globalError(conf, info, "cannot map FFI type: " & typeToString(t))

proc ffiRetKind(conf: ConfigRef; t: PType; info: TLineInfo): MemKind =
  let t = t.skipTypes(abstractInst+{tySink})
  if t.kind in {tyString, tyProc}:
    globalError(conf, info, "cannot map FFI return type: " & typeToString(t))
    return mkBlock
  result = memKind(conf, t)
  if result in {mkBlock, mkNode}:
    globalError(conf, info, "cannot map FFI return type: " & typeToString(t))

proc initFfiSite*(conf: ConfigRef; sym: PSym; args: sink seq[FfiArg];
                  callbacks: sink seq[FfiCallbackSig];
                  fixedArgs: int; info: TLineInfo): FfiSite =
  let ret = sym.typ.returnType
  let hasResult = ret != nil and not isEmptyType(ret)
  result = FfiSite(fn: importcSymbol(conf, sym),
                   abi: mapCallConv(conf, sym.typ.callConv, info),
                   args: args, callbacks: callbacks, fixedArgs: fixedArgs,
                   ret: if hasResult: ffiRetKind(conf, ret, info) else: mkBlock,
                   hasResult: hasResult)

proc ffiType(k: MemKind; promote: bool): ptr libffi.Type =
  ## `promote`: the C default argument promotions of variadic arguments.
  case k
  of mkI8: result = if promote: addr type_sint32 else: addr type_sint8
  of mkU8: result = if promote: addr type_sint32 else: addr type_uint8
  of mkI16: result = if promote: addr type_sint32 else: addr type_sint16
  of mkU16: result = if promote: addr type_sint32 else: addr type_uint16
  of mkI32: result = addr type_sint32
  of mkU32: result = addr type_uint32
  of mkI64: result = addr type_sint64
  of mkU64: result = addr type_uint64
  of mkF32: result = if promote: addr type_double else: addr type_float
  of mkF64: result = addr type_double
  of mkPtr: result = addr type_pointer
  of mkBlock, mkNode: result = addr type_void

proc loadFfiArg*(k: MemKind; p: pointer): int64 {.inline.} =
  ## Reads a C callback argument pointed to by libffi's `args[i]` into
  ## the VM's 64-bit register representation.
  case k
  of mkI8: int64(cast[ptr int8](p)[])
  of mkU8: int64(cast[ptr uint8](p)[])
  of mkI16: int64(cast[ptr int16](p)[])
  of mkU16: int64(cast[ptr uint16](p)[])
  of mkI32: int64(cast[ptr int32](p)[])
  of mkU32: int64(cast[ptr uint32](p)[])
  of mkI64: cast[ptr int64](p)[]
  of mkU64: cast[int64](cast[ptr uint64](p)[])
  of mkF32: cast[int64](float64(cast[ptr float32](p)[]))
  of mkF64: cast[int64](cast[ptr float64](p)[])
  of mkPtr: cast[int64](toAddr(cast[ptr pointer](p)[]))
  of mkBlock, mkNode: 0'i64

proc zeroFfiReturn*(k: MemKind; ret: pointer) {.inline.} =
  if ret.isNil: return
  case k
  of mkI8, mkI16, mkI32: cast[ptr libffi.SArg](ret)[] = 0
  of mkU8, mkU16, mkU32: cast[ptr uint](ret)[] = 0
  of mkI64: cast[ptr int64](ret)[] = 0
  of mkU64: cast[ptr uint64](ret)[] = 0
  of mkF32: cast[ptr float32](ret)[] = 0.0'f32
  of mkF64: cast[ptr float64](ret)[] = 0.0'f64
  of mkPtr: cast[ptr pointer](ret)[] = nil
  of mkBlock, mkNode: discard

proc storeFfiReturn*(k: MemKind; val: int64; ret: pointer) {.inline.} =
  ## Writes a VM 64-bit register return value into libffi's `ret` slot,
  ## honoring libffi's `ffi_arg`/`ffi_sarg` widening for sub-word integers.
  if ret.isNil: return
  case k
  of mkI8: cast[ptr libffi.SArg](ret)[] = libffi.SArg(cast[int8](val))
  of mkU8: cast[ptr uint](ret)[] = uint(cast[uint8](val))
  of mkI16: cast[ptr libffi.SArg](ret)[] = libffi.SArg(cast[int16](val))
  of mkU16: cast[ptr uint](ret)[] = uint(cast[uint16](val))
  of mkI32: cast[ptr libffi.SArg](ret)[] = libffi.SArg(cast[int32](val))
  of mkU32: cast[ptr uint](ret)[] = uint(cast[uint32](val))
  of mkI64: cast[ptr int64](ret)[] = val
  of mkU64: cast[ptr uint64](ret)[] = cast[uint64](val)
  of mkF32: cast[ptr float32](ret)[] = float32(cast[float64](val))
  of mkF64: cast[ptr float64](ret)[] = cast[float64](val)
  of mkPtr: cast[ptr pointer](ret)[] = toPtr(cast[Address](val))
  of mkBlock, mkNode: discard

proc ffiClosureTrampoline(cif: ptr TCif; ret: pointer;
                          args: ptr UncheckedArray[pointer];
                          userData: pointer) {.cdecl.} =
  let entry = cast[ptr FfiClosureEntryObj](userData)
  entry.invoker(entry.ctx, entry.prc, addr entry.sig, ret, args)

proc getOrCreateClosure*(conf: ConfigRef; pool: var FfiClosurePool;
                         ctx: pointer; prc: PSym; sig: FfiCallbackSig;
                         invoker: FfiCallbackInvoker; info: TLineInfo): pointer =
  ## Returns a cached executable C function pointer for `(prc, sig)`,
  ## allocating and preparing a libffi closure on first use. The closure stays
  ## alive until `pool.dispose` (or pool destruction) so foreign code can
  ## retain callbacks across calls and observe stable pointer identity.
  let key = FfiClosureKey(procId: prc.itemId, abi: sig.abi,
                          hasResult: sig.hasResult, ret: sig.ret,
                          params: sig.params)
  let existing = pool.entries.getOrDefault(key)
  if existing != nil:
    return existing.codePtr

  var entry = new(FfiClosureEntryObj)
  entry.ctx = ctx
  entry.prc = prc
  entry.invoker = invoker
  entry.sig = sig
  entry.argTypes = newSeq[ptr libffi.Type](sig.params.len)
  for i in 0..<sig.params.len:
    entry.argTypes[i] = ffiType(sig.params[i], false)

  let rtype = if sig.hasResult: ffiType(sig.ret, false) else: addr type_void
  let atypes = if entry.argTypes.len > 0: addr entry.argTypes[0] else: nil
  let cifStatus = prepCif(addr entry.cif, sig.abi, cuint(sig.params.len), rtype, atypes)
  if cifStatus != OK:
    globalError(conf, info, "error preparing FFI callback signature")

  var codePtr: pointer = nil
  let closure = ffiClosureAlloc(FfiClosureAllocSize, addr codePtr)
  if closure.isNil or codePtr.isNil:
    if not closure.isNil:
      ffiClosureFree(closure)
    globalError(conf, info, "failed to allocate FFI closure")

  let prepStatus = ffiPrepClosureLoc(closure, addr entry.cif,
                                     ffiClosureTrampoline,
                                     addr entry[], codePtr)
  if prepStatus != OK:
    ffiClosureFree(closure)
    globalError(conf, info, "failed to prepare FFI closure")

  entry.closure = closure
  entry.codePtr = codePtr
  pool.entries[key] = entry
  result = codePtr

proc callForeign*(conf: ConfigRef; site: FfiSite; args, res: Address;
                  info: TLineInfo;
                  resolveCallback: FfiCallbackResolver = nil;
                  ctx: pointer = nil) =
  ## calls `site.fn`; the arguments are in the VM's slots at `args`, the
  ## result is written to the slot at `res`. Registers hold scalars widened
  ## to 64 bits, so on a little endian host the slot itself can be passed for
  ## every integral type.
  var cif = default(TCif)
  var sig = default(ParamList)
  var cargs = default(ArgList)
  # floats are widened to `float64` in registers, strings need their data
  # pointer, and callbacks resolve to executable closure pointers: such
  # arguments are passed via this scratch space.
  var scratch = newSeq[uint64](site.args.len)
  var empty = 0'u8
  for i in 0..<site.args.len:
    let a = site.args[i]
    let promote = i >= site.fixedArgs
    sig[i] = ffiType(a.kind, promote)
    let slot = args +! a.offset
    if a.isString:
      let p = ld[Address](slot +! StrPayloadOffset)
      scratch[i] = if p == 0: uint64(toAddr(addr empty))
                   else: uint64(p +! PayloadDataOffset)
      cargs[i] = addr scratch[i]
    elif a.callbackIdx >= 0:
      let fnAddr = ld[Address](slot)
      if fnAddr == 0:
        scratch[i] = 0
      else:
        if resolveCallback.isNil:
          globalError(conf, info, "FFI callback resolver is unavailable")
        let cbPtr = resolveCallback(ctx, fnAddr, site.callbacks[a.callbackIdx], info)
        if cbPtr.isNil: return
        cast[ptr pointer](addr scratch[i])[] = cbPtr
      cargs[i] = addr scratch[i]
    elif a.kind == mkF32 and not promote:
      cast[ptr float32](addr scratch[i])[] = float32(ld[float64](slot))
      cargs[i] = addr scratch[i]
    else:
      cargs[i] = toPtr(slot)
  let rtype = if site.hasResult: ffiType(site.ret, false) else: addr type_void
  let status =
    if site.fixedArgs < site.args.len:
      prepCifVar(cif, site.abi, cuint(site.fixedArgs), cuint(site.args.len), rtype, sig)
    else:
      prep_cif(cif, site.abi, cuint(site.args.len), rtype, sig)
  if status != OK:
    globalError(conf, info, "error in FFI call")
  # libffi widens integral results to at least `ffi_arg`:
  var ret: uint64 = 0
  libffi.call(cif, site.fn, addr ret, cargs)
  if site.hasResult:
    let v =
      case site.ret
      of mkI8: int64(cast[int8](ret))
      of mkU8: int64(cast[uint8](ret))
      of mkI16: int64(cast[int16](ret))
      of mkU16: int64(cast[uint16](ret))
      of mkI32: int64(cast[int32](ret))
      of mkU32: int64(cast[uint32](ret))
      of mkF32: cast[int64](float64(cast[ptr float32](addr ret)[]))
      else: cast[int64](ret)
    st[int64](res, v)
