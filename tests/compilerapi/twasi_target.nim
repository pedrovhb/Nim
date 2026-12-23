discard """
  output: "wasi target tests passed"
  joinable: false
"""

import "../../compiler" / [platform, options, extccomp, condsyms, pathutils, lineinfos]
import std/[os, osproc, strutils]

const nimExe = getCurrentCompilerExe()

proc testPlatformAndOptions() =
  doAssert nameToOS("wasi") == osWasi
  doAssert nameToOS("Wasi") == osWasi
  doAssert OS[osWasi].name == "Wasi"
  doAssert OS[osWasi].exeExt == ".wasm"
  doAssert OS[osWasi].dllFrmt == "$1.wasm"
  doAssert ospPosix in OS[osWasi].props
  doAssert ospNeedsPIC notin OS[osWasi].props

  let conf = newConfigRef()
  initDefines(conf.symbols)
  setTarget(conf.target, osWasi, cpuWasm32)
  doAssert conf.isDefined("wasi")
  doAssert conf.isDefined("posix")
  doAssert conf.isDefined("unix")
  doAssert conf.isDefined("wasm32")
  doAssert conf.isDefined("wasm")
  doAssert conf.isDefined("cpu32")
  doAssert not conf.isDefined("linux")

  setTarget(conf.target, osWasi, cpuWasm64)
  doAssert conf.isDefined("wasm64")
  doAssert conf.isDefined("wasm")
  doAssert conf.isDefined("cpu64")

proc testExtccompCommands() =
  let tmpBase = getTempDir() / ("nim_wasi_target_ext_" & $getCurrentProcessId())
  let fakeSdk = tmpBase / "sdk"
  createDir(fakeSdk / "bin")
  let oldSdk = getEnv("WASI_SDK_PATH")
  let oldSysroot = getEnv("WASI_SYSROOT")
  try:
    putEnv("WASI_SDK_PATH", fakeSdk)
    delEnv("WASI_SYSROOT")

    let conf = newConfigRef()
    initDefines(conf.symbols)
    setTarget(conf.target, osWasi, cpuWasm32)
    conf.backend = backendC
    conf.libpath = AbsoluteDir(tmpBase)
    conf.projectPath = AbsoluteDir(tmpBase)
    setCC(conf, "clang", unknownLineInfo)

    let cfile = Cfile(
      nimname: "sample",
      cname: AbsoluteFile(tmpBase / "sample.nim.c"),
      obj: AbsoluteFile(tmpBase / "sample.nim.c.o"),
      flags: {}
    )
    let cmdDefault = getCompileCFileCmd(conf, cfile)
    doAssert (fakeSdk / "bin" / "clang") in cmdDefault
    doAssert "--target=wasm32-wasip2" in cmdDefault

    # Explicit cCompilerPath takes precedence over WASI_SDK_PATH.
    conf.cCompilerPath = "/custom/clang/bin"
    let cmdCustomPath = getCompileCFileCmd(conf, cfile)
    doAssert "/custom/clang/bin/clang" in cmdCustomPath
    conf.cCompilerPath = ""

    # Preview 1 & threads
    defineSymbol(conf.symbols, "wasiPreview1")
    doAssert "--target=wasm32-wasip1" in getCompileCFileCmd(conf, cfile)
    defineSymbol(conf.symbols, "wasiThreads")
    doAssert "--target=wasm32-wasip1-threads" in getCompileCFileCmd(conf, cfile)
    undefSymbol(conf.symbols, "wasiPreview1")
    undefSymbol(conf.symbols, "wasiThreads")

    # Preview 3
    defineSymbol(conf.symbols, "wasiPreview3")
    doAssert "--target=wasm32-wasip3" in getCompileCFileCmd(conf, cfile)
    undefSymbol(conf.symbols, "wasiPreview3")

    # Memory64
    setTarget(conf.target, osWasi, cpuWasm64)
    doAssert "--target=wasm64-wasip2" in getCompileCFileCmd(conf, cfile)

    # Explicit triple override
    defineSymbol(conf.symbols, "wasiTarget", "wasm32-wasip2-custom")
    doAssert "--target=wasm32-wasip2-custom" in getCompileCFileCmd(conf, cfile)
  finally:
    if oldSdk.len > 0: putEnv("WASI_SDK_PATH", oldSdk) else: delEnv("WASI_SDK_PATH")
    if oldSysroot.len > 0: putEnv("WASI_SYSROOT", oldSysroot) else: delEnv("WASI_SYSROOT")
    removeDir(tmpBase)

proc runGenScript(workDir, name, src: string; extraArgs: openArray[string]): tuple[script, ccode: string] =
  let srcPath = workDir / (name & ".nim")
  let cacheDir = workDir / ("cache_" & name)
  writeFile(srcPath, src)
  var args = @[
    "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
    "--noNimblePath", "--hints:off", "--os:wasi",
    "--nimcache:" & cacheDir
  ]
  for a in extraArgs: args.add a
  args.add srcPath
  let (output, exitCode) = execCmdEx(quoteShell(nimExe) & " " & quoteShellCommand(args))
  doAssert exitCode == 0, "Failed for " & name & ":\n" & output
  result.script = readFile(cacheDir / ("compile_" & name & ".sh"))
  result.ccode = readFile(cacheDir / ("@m" & name & ".nim.c"))

proc testCodegenAndScripts() =
  let workDir = getTempDir() / ("nim_wasi_codegen_" & $getCurrentProcessId())
  createDir(workDir)
  try:
    let cmdRes = runGenScript(workDir, "cmd_app", """
static:
  doAssert hostOS == "wasi"
  doAssert hostCPU == "wasm32"
  doAssert defined(wasi)
  doAssert defined(wasm32)
  doAssert defined(posix)
  doAssert defined(noSignalHandler)
  doAssert not compileOption("threads")
echo "hi"
""", [])
    doAssert "--target=wasm32-wasip2" in cmdRes.script
    doAssert "-mexec-model=reactor" notin cmdRes.script
    doAssert "-ldl" notin cmdRes.script
    doAssert "int main(int argc, char** args)" in cmdRes.ccode
    doAssert "NimMainInit" notin cmdRes.ccode

    let reactorRes = runGenScript(workDir, "reactor_app", """
var gState = "alive"
proc ping(): int32 {.exportc.} = int32(gState.len)
""", ["--noMain:on"])
    doAssert "--target=wasm32-wasip2" in reactorRes.script
    doAssert "-mexec-model=reactor" in reactorRes.script
    doAssert "-shared" notin reactorRes.script
    doAssert "int main(" notin reactorRes.ccode
    doAssert "nimMainInitialized" in reactorRes.ccode
    doAssert "__attribute__((constructor)) NimMainInit(void)" in reactorRes.ccode
    doAssert "NimDestroyGlobals" in reactorRes.ccode

    doAssert "-Wl,-z,stack-size=" notin cmdRes.script
    doAssert "-lwasi-emulated-getpid" notin cmdRes.script

    let reactorDefineRes = runGenScript(workDir, "reactor_def", """
var gState = "alive"
proc ping(): int32 {.exportc.} = int32(gState.len)
""", ["-d:wasiReactor", "-d:wasiCoreModule",
       "-d:wasiStackSize:4194304", "-d:wasiEmulatedGetpid"])
    doAssert "-mexec-model=reactor" in reactorDefineRes.script
    doAssert "-Wl,--skip-wit-component" in reactorDefineRes.script
    doAssert "-Wl,-z,stack-size=4194304" in reactorDefineRes.script
    doAssert "-lwasi-emulated-getpid" in reactorDefineRes.script
    doAssert "int main(" notin reactorDefineRes.ccode
    doAssert "NimDestroyGlobals" in reactorDefineRes.ccode
    doAssert "__attribute__((constructor)) NimMainInit(void)" in reactorDefineRes.ccode

    let noAutoInitRes = runGenScript(workDir, "reactor_manual", """
proc ping(): int32 {.exportc.} = 1'i32
""", ["--noMain:on", "-d:nimWasiNoAutoInit"])
    doAssert "-mexec-model=reactor" in noAutoInitRes.script
    doAssert "nimMainInitialized" in noAutoInitRes.ccode
    doAssert "NimMainInit" notin noAutoInitRes.ccode

    let appLibRes = runGenScript(workDir, "reactor_lib", """
proc ping(): int32 {.exportc.} = 1'i32
""", ["--app:lib"])
    doAssert "-mexec-model=reactor" in appLibRes.script
    doAssert "-shared" notin appLibRes.script
    doAssert "int main(" notin appLibRes.ccode
    doAssert "__attribute__((constructor)) NimMainInit(void)" in appLibRes.ccode

    let p1Res = runGenScript(workDir, "p1_app", "echo 1\n", ["-d:wasiPreview1"])
    doAssert "--target=wasm32-wasip1" in p1Res.script

    let wasm64Res = runGenScript(workDir, "m64_app", """
static:
  doAssert hostCPU == "wasm64"
  doAssert sizeof(int) == 8
echo 1
""", ["--cpu:wasm64"])
    doAssert "--target=wasm64-wasip2" in wasm64Res.script
  finally:
    removeDir(workDir)

testPlatformAndOptions()
testExtccompCommands()
testCodegenAndScripts()
echo "wasi target tests passed"
