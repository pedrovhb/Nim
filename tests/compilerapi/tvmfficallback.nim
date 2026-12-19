discard """
  output: "VM FFI callbacks passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

## Exercises compile-time FFI C-callback closures when compiled with
## `-d:nimHasLibFFI`, and verifies clean rejection when FFI is disabled.
import "../../compiler" / [ast, condsyms, idents, lineinfos, llstream,
  modulegraphs, modules, nimeval, options, pathutils, pipelines, vm, vmdef]
import std/[importutils, os]

when hasFFI:
  import "../../compiler/vmffi"
  import std/strutils

when defined(linux) or defined(bsd):
  {.passL: "-Wl,--export-dynamic".}

privateAccess(Interpreter)

type ScriptError = object of CatchableError

# --- Native C-ABI helper functions exported from this test binary ---

type
  CbI8 = proc(a, b: int8): int8 {.cdecl.}
  CbU8 = proc(a, b: uint8): uint8 {.cdecl.}
  CbI16 = proc(a, b: int16): int16 {.cdecl.}
  CbU16 = proc(a, b: uint16): uint16 {.cdecl.}
  CbI32 = proc(a, b: int32): int32 {.cdecl.}
  CbU32 = proc(a, b: uint32): uint32 {.cdecl.}
  CbI64 = proc(a, b: int64): int64 {.cdecl.}
  CbU64 = proc(a, b: uint64): uint64 {.cdecl.}
  CbF32 = proc(a, b: float32): float32 {.cdecl.}
  CbF64 = proc(a, b: float64): float64 {.cdecl.}
  CbBool = proc(a, b: bool): bool {.cdecl.}
  CbPtr = proc(p: pointer; delta: cint): pointer {.cdecl.}
  CbVoidCtx = proc(ctx: pointer; step: cint) {.cdecl.}
  CbVarParam = proc(x: var cint; delta: cint) {.cdecl.}
  CbStdCall = proc(a, b: cint): cint {.stdcall.}
  CbUnary = proc(x: cint): cint {.cdecl.}
  CbReent = proc(depth, acc: cint): cint {.cdecl.}

proc cbApplyI8(a, b: int8; f: CbI8): int8 {.exportc: "nim_vm_cb_i8", cdecl, dynlib.} = f(a, b)
proc cbApplyU8(a, b: uint8; f: CbU8): uint8 {.exportc: "nim_vm_cb_u8", cdecl, dynlib.} = f(a, b)
proc cbApplyI16(a, b: int16; f: CbI16): int16 {.exportc: "nim_vm_cb_i16", cdecl, dynlib.} = f(a, b)
proc cbApplyU16(a, b: uint16; f: CbU16): uint16 {.exportc: "nim_vm_cb_u16", cdecl, dynlib.} = f(a, b)
proc cbApplyI32(a, b: int32; f: CbI32): int32 {.exportc: "nim_vm_cb_i32", cdecl, dynlib.} = f(a, b)
proc cbApplyU32(a, b: uint32; f: CbU32): uint32 {.exportc: "nim_vm_cb_u32", cdecl, dynlib.} = f(a, b)
proc cbApplyI64(a, b: int64; f: CbI64): int64 {.exportc: "nim_vm_cb_i64", cdecl, dynlib.} = f(a, b)
proc cbApplyU64(a, b: uint64; f: CbU64): uint64 {.exportc: "nim_vm_cb_u64", cdecl, dynlib.} = f(a, b)
proc cbApplyF32(a, b: float32; f: CbF32): float32 {.exportc: "nim_vm_cb_f32", cdecl, dynlib.} = f(a, b)
proc cbApplyF64(a, b: float64; f: CbF64): float64 {.exportc: "nim_vm_cb_f64", cdecl, dynlib.} = f(a, b)
proc cbApplyBool(a, b: bool; f: CbBool): bool {.exportc: "nim_vm_cb_bool", cdecl, dynlib.} = f(a, b)
proc cbApplyPtr(p: pointer; delta: cint; f: CbPtr): pointer {.exportc: "nim_vm_cb_ptr", cdecl, dynlib.} = f(p, delta)
proc cbApplyStdCall(a, b: cint; f: CbStdCall): cint {.exportc: "nim_vm_cb_stdcall", cdecl, dynlib.} = f(a, b)

proc cbRepeatVoid(ctx: pointer; n: cint; f: CbVoidCtx) {.exportc: "nim_vm_cb_repeat_void", cdecl, dynlib.} =
  for i in 1'i32..n:
    f(ctx, i)

proc cbMutateVar(x: var cint; delta: cint; f: CbVarParam) {.exportc: "nim_vm_cb_var_param", cdecl, dynlib.} =
  f(x, delta)

proc cbIsNull(f: CbUnary): cint {.exportc: "nim_vm_cb_is_null", cdecl, dynlib.} =
  if f == nil: 1'i32 else: 0'i32

proc cbSamePtr(a, b: CbUnary): cint {.exportc: "nim_vm_cb_same_ptr", cdecl, dynlib.} =
  if cast[pointer](a) == cast[pointer](b): 1'i32 else: 0'i32

var gRetainedCb: CbUnary = nil

proc cbRegister(f: CbUnary) {.exportc: "nim_vm_cb_register", cdecl, dynlib.} =
  gRetainedCb = f

proc cbFireRegistered(x: cint): cint {.exportc: "nim_vm_cb_fire_registered", cdecl, dynlib.} =
  if gRetainedCb == nil: return -9999'i32
  result = gRetainedCb(x)

proc cbReentStep(depth, acc: cint; f: CbReent): cint {.exportc: "nim_vm_cb_reent", cdecl, dynlib.} =
  result = f(depth, acc + depth)

proc cbExtraSite(x: cint): cint {.exportc: "nim_vm_cb_extra_site", cdecl, dynlib.} =
  result = x * 3 + 1

var gLoopCalls: cint = 0

proc cbCallTwice(f: CbUnary): cint {.exportc: "nim_vm_cb_call_twice", cdecl, dynlib.} =
  gLoopCalls = 0
  let a = f(1)
  inc gLoopCalls
  let b = f(2)
  inc gLoopCalls
  result = a + b

proc cbNativeUnary(x: cint): cint {.exportc: "nim_vm_cb_native_unary", cdecl, dynlib.} =
  result = x + 100

proc cbApplyUnary(x: cint; f: CbUnary): cint {.exportc: "nim_vm_cb_apply_unary", cdecl, dynlib.} =
  result = f(x)

proc cbResetCalls() {.exportc: "nim_vm_cb_reset_calls", cdecl, dynlib.} =
  gLoopCalls = 0

proc cbGetCalls(): cint {.exportc: "nim_vm_cb_get_calls", cdecl, dynlib.} =
  result = gLoopCalls

# --- Embedded VM evaluation harness ---

proc diagnostic(config: ConfigRef; info: TLineInfo; message: string;
                severity: Severity) {.gcsafe.} =
  if severity == Error and config.errorCounter >= config.errorMax:
    raise newException(ScriptError, message)

proc evaluate(source: string; enableFfi = false;
              closureCount: ptr int = nil): string =
  let standardLibrary = findNimStdLibCompileTime()
  let config = newConfigRef()
  config.structuredErrorHook = diagnostic
  config.writelnHook = proc(msg: string) {.gcsafe.} = discard
  config.verbosity = 0
  initDefines(config.symbols)
  defineSymbol(config.symbols, "nimscript")
  if enableFfi:
    config.features.incl compiletimeFFI
  config.libpath = AbsoluteDir(standardLibrary)
  for directory in [standardLibrary, standardLibrary / "pure",
                    standardLibrary / "core"]:
    config.searchPaths.add AbsoluteDir(directory)
  let identifiers = newIdentCache()
  let graph = newModuleGraph(identifiers, config)
  graph.connectPipelineCallbacks()
  let main = graph.makeModule(currentSourcePath().parentDir / "ffi_callbacks_case.nim")
  main.incl sfMainModule
  let idgen = idGeneratorFromModule(main)
  let context = newCtx(main, identifiers, graph, idgen)
  context.mode = emRepl
  context.registerAdditionalOps()
  graph.vm = context
  graph.setPipeLinePass(EvalPass)
  graph.compilePipelineSystemModule()
  defer:
    when hasFFI:
      if closureCount != nil:
        closureCount[] = context.ffiClosures.len
      dispose(context.ffiClosures)
    disposeMemory(context.mem)
  try:
    discard processPipelineModule(graph, main, idgen, llStreamOpen(source))
  except ScriptError as error:
    result = error.msg

# Without compiletimeFFI enabled, passing a callback to an importc proc fails cleanly.
block disabledControl:
  let err = evaluate("""
type Cb = proc(x: cint): cint {.cdecl.}
proc apply(x: cint; f: Cb): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}
proc inc1(x: cint): cint {.cdecl.} = x + 1
discard apply(5, inc1)
""", enableFfi = false)
  doAssert err.len > 0

when hasFFI:
  block qsortAndScalars:
    var count = 0
    let err = evaluate("""
type
  Cmp = proc(a, b: pointer): cint {.cdecl.}
  CbI8 = proc(a, b: int8): int8 {.cdecl.}
  CbU8 = proc(a, b: uint8): uint8 {.cdecl.}
  CbI16 = proc(a, b: int16): int16 {.cdecl.}
  CbU16 = proc(a, b: uint16): uint16 {.cdecl.}
  CbI32 = proc(a, b: int32): int32 {.cdecl.}
  CbU32 = proc(a, b: uint32): uint32 {.cdecl.}
  CbI64 = proc(a, b: int64): int64 {.cdecl.}
  CbU64 = proc(a, b: uint64): uint64 {.cdecl.}
  CbF32 = proc(a, b: float32): float32 {.cdecl.}
  CbF64 = proc(a, b: float64): float64 {.cdecl.}
  CbBool = proc(a, b: bool): bool {.cdecl.}
  CbPtr = proc(p: pointer; delta: cint): pointer {.cdecl.}
  CbVoidCtx = proc(ctx: pointer; step: cint) {.cdecl.}
  CbVarParam = proc(x: var cint; delta: cint) {.cdecl.}
  CbStdCall = proc(a, b: cint): cint {.stdcall.}
  CbUnary = proc(x: cint): cint {.cdecl.}

proc c_qsort(base: pointer; nmemb, size: csize_t; cmp: Cmp) {.importc: "qsort", cdecl.}
proc applyI8(a, b: int8; f: CbI8): int8 {.importc: "nim_vm_cb_i8", cdecl.}
proc applyU8(a, b: uint8; f: CbU8): uint8 {.importc: "nim_vm_cb_u8", cdecl.}
proc applyI16(a, b: int16; f: CbI16): int16 {.importc: "nim_vm_cb_i16", cdecl.}
proc applyU16(a, b: uint16; f: CbU16): uint16 {.importc: "nim_vm_cb_u16", cdecl.}
proc applyI32(a, b: int32; f: CbI32): int32 {.importc: "nim_vm_cb_i32", cdecl.}
proc applyU32(a, b: uint32; f: CbU32): uint32 {.importc: "nim_vm_cb_u32", cdecl.}
proc applyI64(a, b: int64; f: CbI64): int64 {.importc: "nim_vm_cb_i64", cdecl.}
proc applyU64(a, b: uint64; f: CbU64): uint64 {.importc: "nim_vm_cb_u64", cdecl.}
proc applyF32(a, b: float32; f: CbF32): float32 {.importc: "nim_vm_cb_f32", cdecl.}
proc applyF64(a, b: float64; f: CbF64): float64 {.importc: "nim_vm_cb_f64", cdecl.}
proc applyBool(a, b: bool; f: CbBool): bool {.importc: "nim_vm_cb_bool", cdecl.}
proc applyPtr(p: pointer; delta: cint; f: CbPtr): pointer {.importc: "nim_vm_cb_ptr", cdecl.}
proc applyStdCall(a, b: cint; f: CbStdCall): cint {.importc: "nim_vm_cb_stdcall", cdecl.}
proc repeatVoid(ctx: pointer; n: cint; f: CbVoidCtx) {.importc: "nim_vm_cb_repeat_void", cdecl.}
proc mutateVar(x: var cint; delta: cint; f: CbVarParam) {.importc: "nim_vm_cb_var_param", cdecl.}
proc isNull(f: CbUnary): cint {.importc: "nim_vm_cb_is_null", cdecl.}
proc samePtr(a, b: CbUnary): cint {.importc: "nim_vm_cb_same_ptr", cdecl.}
proc regCb(f: CbUnary) {.importc: "nim_vm_cb_register", cdecl.}
proc fireCb(x: cint): cint {.importc: "nim_vm_cb_fire_registered", cdecl.}
proc nativeUnary(x: cint): cint {.importc: "nim_vm_cb_native_unary", cdecl.}
proc applyUnary(x: cint; f: CbUnary): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}

# 1. libc qsort ascending & descending
proc cmpAsc(a, b: pointer): cint {.cdecl.} =
  let x = cast[ptr cint](a)[]
  let y = cast[ptr cint](b)[]
  if x < y: -1'i32 elif x > y: 1'i32 else: 0'i32

proc cmpDesc(a, b: pointer): cint {.cdecl.} =
  -cmpAsc(a, b)

var arr = [42'i32, -7, 19, 0, -100, 5, 19, 8]
c_qsort(addr arr[0], csize_t(arr.len), csize_t(sizeof(cint)), cmpAsc)
doAssert arr == [-100'i32, -7, 0, 5, 8, 19, 19, 42]
c_qsort(addr arr[0], csize_t(arr.len), csize_t(sizeof(cint)), cmpDesc)
doAssert arr == [42'i32, 19, 19, 8, 5, 0, -7, -100]

# 2. All scalar, float, bool, pointer, void, var, and stdcall types
proc fnI8(a, b: int8): int8 {.cdecl.} = a - b
proc fnU8(a, b: uint8): uint8 {.cdecl.} = a + b
proc fnI16(a, b: int16): int16 {.cdecl.} = a - b
proc fnU16(a, b: uint16): uint16 {.cdecl.} = a + b
proc fnI32(a, b: int32): int32 {.cdecl.} = a - b
proc fnU32(a, b: uint32): uint32 {.cdecl.} = a xor b
proc fnI64(a, b: int64): int64 {.cdecl.} = a + b
proc fnU64(a, b: uint64): uint64 {.cdecl.} = a xor b
proc fnF32(a, b: float32): float32 {.cdecl.} = a * b + 0.5'f32
proc fnF64(a, b: float64): float64 {.cdecl.} = a / b - 1.25'f64
proc fnBool(a, b: bool): bool {.cdecl.} = a xor b
proc fnPtr(p: pointer; delta: cint): pointer {.cdecl.} =
  cast[ptr cint](p)[] += delta
  result = p
proc fnStd(a, b: cint): cint {.stdcall.} = a * 10 + b

doAssert applyI8(-100'i8, 28'i8, fnI8) == -128'i8
doAssert applyI8(100'i8, -27'i8, fnI8) == 127'i8
doAssert applyU8(200'u8, 55'u8, fnU8) == 255'u8
doAssert applyI16(-30000'i16, 2768'i16, fnI16) == -32768'i16
doAssert applyU16(60000'u16, 5535'u16, fnU16) == 65535'u16
doAssert applyI32(-2_000_000_000'i32, 147_483_648'i32, fnI32) == low(int32)
doAssert applyU32(0xF0F0_0F0F'u32, 0x0F0F_F0F0'u32, fnU32) == high(uint32)
doAssert applyI64(9_000_000_000_000'i64, -123_456_789'i64, fnI64) == 8_999_876_543_211'i64
doAssert applyU64(0xFFFF_0000_FFFF_0000'u64, 0x0000_FFFF_0000_FFFF'u64, fnU64) == high(uint64)
doAssert applyF32(-3.5'f32, 2.0'f32, fnF32) == -6.5'f32
doAssert applyF64(15.0'f64, 4.0'f64, fnF64) == 2.5'f64
doAssert applyBool(true, false, fnBool) == true
doAssert applyBool(true, true, fnBool) == false
doAssert applyStdCall(4'i32, 2'i32, fnStd) == 42'i32

var target: cint = 10
let retPtr = applyPtr(addr target, 32'i32, fnPtr)
doAssert retPtr == addr target
doAssert target == 42'i32

# 3. Stateful ctx: pointer & var parameter
type AccState = object
  sum: int32
  calls: int32

proc onStep(ctx: pointer; step: cint) {.cdecl.} =
  let st = cast[ptr AccState](ctx)
  st.sum += step * step
  inc st.calls

var state = AccState(sum: 0, calls: 0)
repeatVoid(addr state, 5'i32, onStep)
doAssert state.calls == 5
doAssert state.sum == 55

proc bumpVar(x: var cint; delta: cint) {.cdecl.} =
  x += delta

var v: cint = 100
mutateVar(v, -23'i32, bumpVar)
doAssert v == 77'i32

# 4. nil callback handling
var nilCb: CbUnary = nil
doAssert isNull(nil) == 1'i32
doAssert isNull(nilCb) == 1'i32

# 5. Retained callback across C calls & pointer identity
proc addTwo(x: cint): cint {.cdecl.} = x + 2
proc addThree(x: cint): cint {.cdecl.} = x + 3

doAssert isNull(addTwo) == 0'i32
doAssert samePtr(addTwo, addTwo) == 1'i32
doAssert samePtr(addTwo, addThree) == 0'i32
regCb(addTwo)
doAssert fireCb(40'i32) == 42'i32
for i in 0..<20:
  doAssert samePtr(addTwo, addTwo) == 1'i32
  doAssert fireCb(cint(i)) == cint(i + 2)
regCb(nil)
doAssert fireCb(1'i32) == -9999'i32

# 6. Passing an importc proc directly as a callback
doAssert applyUnary(23'i32, nativeUnary) == 123'i32
doAssert samePtr(nativeUnary, nativeUnary) == 1'i32
doAssert samePtr(nativeUnary, addTwo) == 0'i32
""", enableFfi = true, closureCount = addr count)
    doAssert err.len == 0, err
    # 19 distinct VM callback procs were wrapped (nativeUnary is not wrapped).
    doAssert count == 19, "unexpected cached closure count: " & $count

  block reentrancyAndSiteGrowth:
    let err = evaluate("""
type CbReent = proc(depth, acc: cint): cint {.cdecl.}
proc reentStep(depth, acc: cint; f: CbReent): cint {.importc: "nim_vm_cb_reent", cdecl.}
proc extraSite(x: cint): cint {.importc: "nim_vm_cb_extra_site", cdecl.}

proc bounce(depth, acc: cint): cint {.cdecl.} =
  if depth <= 1'i32:
    # Compiling and invoking a new FFI site inside a callback must not
    # invalidate the outer FfiSite reference.
    return extraSite(acc)
  result = reentStep(depth - 1'i32, acc, bounce)

# acc progression: 0 -> +4=4 -> +3=7 -> +2=9 -> +1=10 -> extraSite(10)=31
doAssert reentStep(4'i32, 0'i32, bounce) == 31'i32
""", enableFfi = true)
    doAssert err.len == 0, err

  block exceptionIsolationAndUnhandledPropagation:
    # Handled exception inside callback must be isolated from an outer except block.
    let err = evaluate("""
type CbUnary = proc(x: cint): cint {.cdecl.}
proc applyUnary(x: cint; f: CbUnary): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}

proc guardedCb(x: cint): cint {.cdecl.} =
  doAssert getCurrentException() == nil
  try:
    if x > 0:
      raise newException(ValueError, "inner-boom")
    result = x
  except ValueError as e:
    doAssert e.msg == "inner-boom"
    result = x * 10

var outerSeen = ""
try:
  raise newException(ValueError, "outer-boom")
except ValueError:
  let r = applyUnary(7'i32, guardedCb)
  doAssert r == 70'i32
  outerSeen = getCurrentException().msg
doAssert outerSeen == "outer-boom"
""", enableFfi = true)
    doAssert err.len == 0, err

    # Unhandled VM exception inside callback must abort cleanly after C returns
    # and prevent subsequent callback invocations in the same foreign call.
    cbResetCalls()
    let unhandled = evaluate("""
type CbUnary = proc(x: cint): cint {.cdecl.}
proc callTwice(f: CbUnary): cint {.importc: "nim_vm_cb_call_twice", cdecl.}
var invocations = 0

proc boom(x: cint): cint {.cdecl.} =
  inc invocations
  if x == 1'i32:
    raise newException(ValueError, "callback-unhandled")
  result = x

discard callTwice(boom)
""", enableFfi = true)
    doAssert "callback-unhandled" in unhandled, unhandled
    doAssert cbGetCalls() == 2'i32 # C finished cleanly without unwinding across C ABI

  block negativeCompileTimeDiagnostics:
    let errClosure = evaluate("""
type Cb = proc(x: cint): cint {.closure.}
proc apply(x: cint; f: Cb): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}
proc f(x: cint): cint = x + 1
discard apply(1, f)
""", enableFfi = true)
    doAssert "cannot pass a closure proc to a foreign proc at compile time" in errClosure, errClosure

    let errNimcall = evaluate("""
type Cb = proc(x: cint): cint {.nimcall.}
proc apply(x: cint; f: Cb): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}
proc f(x: cint): cint {.nimcall.} = x + 1
discard apply(1, f)
""", enableFfi = true)
    doAssert "cannot pass a proc with calling convention" in errNimcall, errNimcall

    let errVarargs = evaluate("""
type Cb = proc(x: cint): cint {.cdecl, varargs.}
proc apply(x: cint; f: Cb): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}
proc f(x: cint): cint {.cdecl, varargs.} = x + 1
discard apply(1, f)
""", enableFfi = true)
    doAssert "cannot pass a varargs proc to a foreign proc at compile time" in errVarargs, errVarargs

    let errBadParam = evaluate("""
type Cb = proc(s: string): cint {.cdecl.}
proc apply(x: cint; f: Cb): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}
proc f(s: string): cint {.cdecl.} = 0
discard apply(1, f)
""", enableFfi = true)
    doAssert "cannot map FFI callback parameter type" in errBadParam, errBadParam

    let errBadRet = evaluate("""
type Pair = object
  a, b: int32
type Cb = proc(x: cint): Pair {.cdecl.}
proc apply(x: cint; f: Cb): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}
proc f(x: cint): Pair {.cdecl.} = Pair(a: x, b: x)
discard apply(1, f)
""", enableFfi = true)
    doAssert "cannot map FFI callback return type" in errBadRet, errBadRet

  block interpreterDisposalLifetime:
    # Repeated createInterpreter -> callback registration -> destroyInterpreter
    # must free every allocated libffi closure under both --mm:orc and --mm:refc.
    let standardLibrary = findNimStdLibCompileTime()
    for cycle in 0..<4:
      let interp = createInterpreter(
        currentSourcePath().parentDir / "destroy_ffi_cb.nim",
        [standardLibrary, currentSourcePath().parentDir,
         standardLibrary / "pure", standardLibrary / "core"])
      let context = PCtx(interp.graph.vm)
      interp.graph.config.features.incl compiletimeFFI
      interp.evalScript(llStreamOpen("""
type CbUnary = proc(x: cint): cint {.cdecl.}
proc applyUnary(x: cint; f: CbUnary): cint {.importc: "nim_vm_cb_apply_unary", cdecl.}
proc mul3(x: cint): cint {.cdecl.} = x * 3
doAssert applyUnary(14'i32, mul3) == 42'i32
"""))
      doAssert context.ffiClosures.len == 1
      if cycle mod 2 == 1:
        # Explicit pre-dispose followed by destroyInterpreter must be idempotent.
        dispose(context.ffiClosures)
        doAssert context.ffiClosures.len == 0
      destroyInterpreter(interp)
      doAssert context.ffiClosures.len == 0

echo "VM FFI callbacks passed"
