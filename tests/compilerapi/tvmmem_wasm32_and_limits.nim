discard """
  output: "vmmem wasm32 and limits passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc; --mm:orc -d:nimVmSmallChunks; --mm:orc -d:nimNoVmOsOps"
"""

import "../../compiler" / [ast, modulegraphs, nimeval,
  options, pathutils, vm, vmdef, vmmem]
import std/[algorithm, importutils, math, os, strutils, tables]

privateAccess(Interpreter)
privateAccess(VmMemory)
privateAccess(Region)
privateAccess(TCtx)

proc testPtrAndAlignment() =
  # Verify toAddr / toPtr roundtrip and zero-extension invariants.
  doAssert toAddr(nil) == 0'u64
  doAssert toPtr(0'u64) == nil
  var localVal = 0x12345678'u32
  let localPtr = addr localVal
  let localAddr = toAddr(localPtr)
  doAssert localAddr != 0'u64
  when sizeof(pointer) == 4:
    doAssert (localAddr shr 32) == 0'u64
  doAssert toPtr(localAddr) == localPtr

  var mem: VmMemory
  # Foreign region must have rawStart == nil and remain untouched by disposeMemory.
  var foreignBuf: array[64, byte]
  foreignBuf[0] = 0x5A'u8
  registerForeign(mem, addr foreignBuf[0], foreignBuf.len)
  let fi = findRegion(mem, toAddr(addr foreignBuf[0]))
  doAssert fi >= 0
  doAssert mem.regions[fi].kind == rgForeign
  doAssert mem.regions[fi].rawStart == nil
  doAssert canRead(mem, toAddr(addr foreignBuf[0]), foreignBuf.len)
  doAssert canWrite(mem, toAddr(addr foreignBuf[0]), foreignBuf.len)

  # Stress small blocks, big blocks (rgBigBlock), globals, consts, and stack alignment.
  var smallPtrs: seq[Address]
  for sz in [1, 7, 16, 17, 128, 256, 1024, 32 * 1024]:
    let p = heapAlloc(mem, sz)
    doAssert p != 0
    doAssert (p and Address(BlockAlign - 1)) == 0
    doAssert isHeapBlock(mem, p)
    smallPtrs.add p

  for r in mem.regions:
    if r.kind != rgForeign:
      doAssert (r.start and Address(BlockAlign - 1)) == 0
      doAssert r.rawStart != nil
      let rawAddr = toAddr(r.rawStart)
      doAssert r.start >= rawAddr
      doAssert r.start - rawAddr < Address(BlockAlign)

  # Stress rgBigBlock alloc/dealloc cycling (verifies rawStart freeing, no double-free,
  # region removal, and interior-pointer rejection).
  let heapBeforeBig = mem.bytesInUse
  let regionsBeforeBig = mem.regions.len
  for iter in 0..<64:
    let req = 33 * 1024 + iter * 137
    let expectedAligned = (req + BlockAlign - 1) and not (BlockAlign - 1)
    let p = heapAlloc(mem, req)
    doAssert (p and Address(BlockAlign - 1)) == 0
    doAssert isHeapBlock(mem, p)
    doAssert not isHeapBlock(mem, p +! 16) # interior pointer inside rgBigBlock
    doAssert mem.bytesInUse == heapBeforeBig + expectedAligned
    doAssert mem.regions.len == regionsBeforeBig + 1
    let ri = findRegion(mem, p -! BlockHeaderSize)
    doAssert ri >= 0 and mem.regions[ri].kind == rgBigBlock
    doAssert mem.regions[ri].start == p -! BlockHeaderSize
    doAssert mem.regions[ri].rawStart != nil
    st[uint64](p, 0xCAFE_BABE_1234_5678'u64)
    st[uint64](p +! (req - 8), 0xDEAD_BEEF_8765_4321'u64)
    doAssert ld[uint64](p) == 0xCAFE_BABE_1234_5678'u64
    doAssert ld[uint64](p +! (req - 8)) == 0xDEAD_BEEF_8765_4321'u64
    doAssert heapDealloc(mem, p)
    doAssert not heapDealloc(mem, p) # double free rejected
    doAssert mem.bytesInUse == heapBeforeBig
    doAssert mem.regions.len == regionsBeforeBig

  for p in smallPtrs:
    doAssert heapDealloc(mem, p)
  doAssert mem.bytesInUse == 0

  # Verify globals, consts, stack frames, and disposeMemory.
  let g = allocGlobal(mem, 64, 8)
  let k = allocConst(mem, 64, 8)
  let f = pushFrame(mem, 128)
  doAssert canWrite(mem, g, 64)
  doAssert canRead(mem, k, 64) and not canWrite(mem, k, 64)
  doAssert canWrite(mem, f, 128)

  disposeMemory(mem)
  doAssert mem.regions.len == 0
  doAssert mem.bytesInUse == 0
  doAssert foreignBuf[0] == 0x5A'u8
  # Repeated disposeMemory must be harmless.
  disposeMemory(mem)
  doAssert mem.regions.len == 0

proc testDirectMemLimitsAndChunks() =
  when defined(nimVmSmallChunks):
    doAssert StackSegmentSize == 128 * 1024
    doAssert HeapChunkSize == 64 * 1024
    doAssert BumpChunkSize == 16 * 1024
  else:
    doAssert StackSegmentSize == 2 * 1024 * 1024
    doAssert HeapChunkSize == 256 * 1024
    doAssert BumpChunkSize == 64 * 1024

  # Configurable small chunks, including blocks larger than heapChunkSize
  # and frames larger than stackSegmentSize.
  var mem = VmMemory(
    stackSegmentSize: 8 * 1024,
    heapChunkSize: 16 * 1024,
    bumpChunkSize: 4 * 1024,
  )
  let g = allocGlobal(mem, 32, 8)
  let gi = findRegion(mem, g)
  doAssert gi >= 0 and mem.regions[gi].size == Address(4 * 1024)

  let pSmall = heapAlloc(mem, 64)
  let hi = findRegion(mem, pSmall -! BlockHeaderSize)
  doAssert hi >= 0 and mem.regions[hi].size == Address(16 * 1024)

  # Small-class block (20 KiB <= 32 KiB MaxSmallBlock) exceeds heapChunkSize (16 KiB):
  # must allocate a chunk large enough rather than overflowing.
  let pMid = heapAlloc(mem, 20 * 1024)
  doAssert (pMid and Address(BlockAlign - 1)) == 0
  doAssert canWrite(mem, pMid, 20 * 1024)
  st[uint64](pMid +! (20 * 1024 - 8), 0x1122334455667788'u64)
  doAssert ld[uint64](pMid +! (20 * 1024 - 8)) == 0x1122334455667788'u64

  # Stack segments: push small frame, then pop and push a frame bigger than stackSegmentSize.
  let m0 = stackMark(mem)
  let f1 = pushFrame(mem, 4 * 1024)
  let s1 = findRegion(mem, f1)
  doAssert s1 >= 0 and mem.regions[s1].size == Address(8 * 1024)
  popFrames(mem, m0)

  let f2 = pushFrame(mem, 12 * 1024)
  doAssert canWrite(mem, f2, 12 * 1024)
  let s2 = findRegion(mem, f2)
  doAssert s2 >= 0 and mem.regions[s2].size == Address(12 * 1024)
  popFrames(mem, m0)
  doAssert stackMark(mem) == m0

  doAssert heapDealloc(mem, pMid)
  doAssert heapDealloc(mem, pSmall)
  doAssert mem.bytesInUse == 0
  disposeMemory(mem)

  # Direct maxBytesInUse enforcement (small blocks, big blocks, realloc, storeString).
  var lim = VmMemory(maxBytesInUse: 40 * 1024, heapChunkSize: 16 * 1024)
  # Exact boundary: 32 KiB small block fits in 40 KiB limit.
  let a = heapAlloc(lim, 32 * 1024)
  doAssert lim.bytesInUse == 32 * 1024

  # 16 KiB small block would push to 48 KiB > 40 KiB -> must fail before alloc.
  var caught = false
  let regionsBefore = lim.regions.len
  try:
    discard heapAlloc(lim, 16 * 1024)
  except VmMemLimitError:
    caught = true
  doAssert caught
  doAssert lim.bytesInUse == 32 * 1024
  doAssert lim.regions.len == regionsBefore

  # Big block (> 32 KiB) exceeding limit -> must fail before hostAlloc / addRegion.
  caught = false
  try:
    discard heapAlloc(lim, 48 * 1024)
  except VmMemLimitError:
    caught = true
  doAssert caught
  doAssert lim.bytesInUse == 32 * 1024
  doAssert lim.regions.len == regionsBefore

  # Realloc exceeding limit -> must fail while preserving original block and bytesInUse.
  st[uint64](a, 0xABCDEF0123456789'u64)
  caught = false
  try:
    discard heapRealloc(lim, a, 64 * 1024)
  except VmMemLimitError:
    caught = true
  doAssert caught
  doAssert lim.bytesInUse == 32 * 1024
  doAssert isHeapBlock(lim, a)
  doAssert ld[uint64](a) == 0xABCDEF0123456789'u64

  # storeString exceeding limit -> must not corrupt destination slot.
  let slot = pushFrame(lim, 16)
  caught = false
  try:
    storeString(lim, slot, repeat('z', 16 * 1024), inConst = false)
  except VmMemLimitError:
    caught = true
  doAssert caught
  doAssert ldInt(slot) == 0
  doAssert ld[Address](slot +! 8) == 0
  doAssert lim.bytesInUse == 32 * 1024

  # Exact boundary remaining (8 KiB): succeeds.
  let b = heapAlloc(lim, 8 * 1024)
  doAssert lim.bytesInUse == 40 * 1024
  doAssert heapDealloc(lim, b)
  doAssert heapDealloc(lim, a)
  doAssert lim.bytesInUse == 0
  disposeMemory(lim)

type MemorySources = ref object
  files: Table[string, string]

proc key(path: string): string =
  normalizedPath(path)

proc providerFor(memory: MemorySources): SourceProvider =
  SourceProvider(
    exists: proc(path: AbsoluteFile): bool {.gcsafe.} =
      memory.files.hasKey(key(path.string)),
    read: proc(path: AbsoluteFile): string {.gcsafe.} =
      let name = key(path.string)
      if not memory.files.hasKey(name):
        raise newException(IOError, "missing virtual source: " & name)
      memory.files[name],
    canonicalize: proc(path: AbsoluteFile): AbsoluteFile {.gcsafe.} =
      AbsoluteFile(key(path.string)),
    listFiles: proc(directory: AbsoluteDir): seq[AbsoluteFile] {.gcsafe.} =
      var names: seq[string]
      for name in memory.files.keys:
        if parentDir(name) == key(directory.string):
          names.add name
      names.sort()
      for name in names:
        result.add AbsoluteFile(name))

proc testInterpreterPureOpsAndLimits() =
  let nativeLibrary = findNimStdLibCompileTime()
  let root = getTempDir() / "nim_compilerapi_vmmem_virtual"
  let library = root / "lib"
  let app = root / "app"
  let mainFile = app / "main.nim"

  let memory = MemorySources(files: initTable[string, string]())
  for path in walkDirRec(nativeLibrary):
    if path.endsWith(".nim") or path.endsWith(".nimble"):
      memory.files[key(library / relativePath(path, nativeLibrary))] = readFile(path)

  memory.files[key(mainFile)] = """
import std/[math, hashes, strutils, times, macros]

let projPath* = getProjectPath()

proc pureCheck*(): string =
  let m = sqrt(16.0) + pow(2.0, 3.0) + floor(2.9) + ceil(0.1)
  let hm = hypot(3.0, 4.0)
  let fm = math.`mod`(17.5, 5.0)
  let h = hash("wasm32-pure")
  var excMsg = ""
  try:
    raise newException(ValueError, "pure-err")
  except ValueError as e:
    excMsg = e.msg
  let ccmp = (cstring("abc") < cstring("abd")) and (cstring("abc") <= cstring("abc"))
  let ct = cpuTime()
  let fstr = $round(3.14159, 2)
  result = $int(m) & ":" & $int(hm) & ":" & $fm & ":" & $(h != 0) & ":" & excMsg & ":" & $ccmp & ":" & $(ct > 0.0) & ":" & fstr

proc addNums*(a, b: int): int = a + b

proc allocBigSingle*(n: int): string =
  result = newString(n)

proc growResultBeyondLimit*(initial, target: int): string =
  result = newString(initial)
  result[0] = 'A'
  result.setLen(target)

proc argAndFail*(payload: string; extra: int): string =
  let n = payload.len
  result = newString(extra + n)
"""

  let provider = providerFor(memory)
  let paths = [library, library / "pure", library / "core"]
  let interp = createInterpreter(mainFile, paths, registerOps = false, sourceProvider = provider)
  let ctx = PCtx(interp.graph.vm)

  # Configure small chunks and register only pure VM ops.
  ctx.mem.stackSegmentSize = 64 * 1024
  ctx.mem.heapChunkSize = 32 * 1024
  ctx.mem.bumpChunkSize = 16 * 1024
  ctx.registerPureVmOps()

  proc revKey(fqname: string): string =
    let parts = fqname.split('.')
    for i in countdown(parts.high, 0):
      if result.len > 0: result.add '.'
      result.add parts[i]

  # Verify core pure callbacks ARE registered.
  for expected in [
    "stdlib.math.sqrt",
    "stdlib.hashes.hashVmImpl",
    "stdlib.formatfloat.addFloatRoundtrip",
    "stdlib.times.cpuTime",
    "stdlib.system.getCurrentExceptionMsg",
    "stdlib.macros.getProjectPath",
  ]:
    doAssert revKey(expected) in ctx.callbackIndex, "Missing pure VM op: " & expected

  # Verify OS / env / process callbacks are NOT registered by registerPureVmOps.
  for forbidden in [
    "stdlib.envvars.getEnv",
    "stdlib.envvars.envPairsImplSeq",
    "stdlib.oscommon.fileExists",
    "stdlib.oscommon.dirExists",
    "stdlib.osdirs.createDir",
    "stdlib.staticos.staticWalkDir",
    "stdlib.os.getCurrentCompilerExe",
    "stdlib.ospaths2.getCurrentDir",
    "stdlib.osproc.execCmdEx",
    "stdlib.syncio.readFile",
    "stdlib.syncio.writeFile",
    "stdlib.system.gorgeEx",
  ]:
    doAssert revKey(forbidden) notin ctx.callbackIndex, "OS op leaked into registerPureVmOps: " & forbidden

  interp.evalScript()

  let pureCheckSym = interp.selectRoutine("pureCheck")
  doAssert pureCheckSym != nil
  let pureOut = interp.callRoutine(pureCheckSym, []).strVal
  doAssert pureOut == "15:5:2.5:true:pure-err:true:true:3.14", "got: " & pureOut

  let projSym = interp.selectUniqueSymbol("projPath")
  doAssert projSym != nil
  doAssert interp.getGlobalValue(projSym).strVal == key(app)

  # Enforce a tight heap ceiling and verify clean VmMemLimitError unwind + recovery.
  let addSym = interp.selectRoutine("addNums")
  let bigSym = interp.selectRoutine("allocBigSingle")
  let growSym = interp.selectRoutine("growResultBeyondLimit")
  let argFailSym = interp.selectRoutine("argAndFail")
  doAssert addSym != nil and bigSym != nil and growSym != nil and argFailSym != nil

  let baselineHeap = ctx.mem.bytesInUse
  let baselineStack = ctx.mem.stackMark()
  ctx.mem.maxBytesInUse = baselineHeap + 64 * 1024

  # 1. Single big allocation > 64 KiB raises VmMemLimitError and leaves bytesInUse clean.
  var caught = false
  try:
    discard interp.callRoutine(bigSym, [newIntNode(nkIntLit, 100_000)])
  except VmMemLimitError:
    caught = true
  doAssert caught
  doAssert ctx.mem.bytesInUse == baselineHeap
  doAssert ctx.mem.stackMark() == baselineStack

  # 2. Partial allocation into `result` followed by growth past limit:
  #    execProc unwind frees `result` so bytesInUse returns to exact baseline.
  caught = false
  try:
    discard interp.callRoutine(growSym, [newIntNode(nkIntLit, 16_000), newIntNode(nkIntLit, 96_000)])
  except VmMemLimitError:
    caught = true
  doAssert caught
  doAssert ctx.mem.bytesInUse == baselineHeap
  doAssert ctx.mem.stackMark() == baselineStack

  # 3. Caller-owned argument + limit failure: argument is freed on unwind.
  caught = false
  try:
    discard interp.callRoutine(argFailSym, [
      newStrNode(nkStrLit, repeat('x', 8_000)),
      newIntNode(nkIntLit, 80_000)
    ])
  except VmMemLimitError:
    caught = true
  doAssert caught
  doAssert ctx.mem.bytesInUse == baselineHeap
  doAssert ctx.mem.stackMark() == baselineStack

  # 4. Subsequent valid VM calls succeed cleanly after limit errors.
  let sumRes = interp.callRoutine(addSym, [newIntNode(nkIntLit, 20), newIntNode(nkIntLit, 22)])
  doAssert sumRes.intVal == 42
  let smallStr = interp.callRoutine(bigSym, [newIntNode(nkIntLit, 1024)])
  doAssert smallStr.strVal.len == 1024
  doAssert ctx.mem.bytesInUse == baselineHeap
  doAssert ctx.mem.stackMark() == baselineStack

  # 5. destroyInterpreter disposes all VM memory and reaches bytesInUse == 0.
  interp.destroyInterpreter()
  doAssert ctx.mem.bytesInUse == 0
  doAssert ctx.mem.regions.len == 0

testPtrAndAlignment()
testDirectMemLimitsAndChunks()
testInterpreterPureOpsAndLimits()
echo "vmmem wasm32 and limits passed"
