discard """
  output: "ftlc backend tests passed"
  joinable: false
"""

import "../../compiler" / [options, extccomp]
import std/[os, osproc, strutils]

const nimExe = getCurrentCompilerExe()

proc runNim(args: seq[string]): tuple[output: string, exitCode: int] =
  execCmdEx(quoteShell(nimExe) & " " & quoteShellCommand(args))

proc testFtlcMetadata() =
  doAssert nameToCC("ftlc") == ccFtlc
  doAssert nameToCC("FTLC") == ccFtlc
  doAssert CC[ccFtlc].name == "ftlc"
  doAssert CC[ccFtlc].compilerExe == "ftlc"

proc testFtlcCodegenAndScripts() =
  let workDir = getTempDir() / ("nim_ftlc_test_" & $getCurrentProcessId())
  createDir(workDir)
  try:
    # Multi-module source testing named closure/openArray typedefs, unnamed ClP_0
    # params across TUs, std/syncio fcntl path, and std/sysatomics + bitops + endians.
    let modA = workDir / "moda.nim"
    let modB = workDir / "modb.nim"
    let app = workDir / "app.nim"
    writeFile(modA, """
type FnA* = proc(alpha: string): string {.closure.}
proc applyA*(f: FnA; s: string): string = f(s)
""")
    writeFile(modB, """
import moda
type FnB* = proc(beta: string): string {.closure.}
proc applyB*(f: FnB; s: string): string = applyA(f, s)
""")
    writeFile(app, """
{.experimental: "views".}
import std/[atomics, bitops, endians, hashes, syncio]
import moda, modb

static:
  doAssert defined(ftlc)

proc sumSlice(xs: openArray[int]): int =
  for x in xs: result += x

var tag = "ok:"
doAssert applyB(proc(gamma: string): string = tag & gamma, "ftlc") == "ok:ftlc"
let nums = [1, 2, 3, 4]
let view: openArray[int] = toOpenArray(nums, 1, 3)
doAssert sumSlice(view) == 9
doAssert countSetBits(0x5555'u32) == 8
var v = 0x12345678'u32
var sw: uint32
swapEndian32(addr sw, addr v)
doAssert sw == 0x78563412'u32
var a: Atomic[int]
a.store(41)
doAssert a.fetchAdd(1) == 41 and a.load() == 42
echo "ftlc_native_ok"
""")

    # 1. Debug build (-O0, single-shot script)
    let cDbg = workDir / "cache_dbg"
    let (oDbg, rcDbg) = runNim(@[
      "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
      "--noNimblePath", "--hints:off", "--cc:ftlc",
      "--nimcache:" & cDbg, app
    ])
    doAssert rcDbg == 0, "ftlc debug compileOnly failed:\n" & oDbg
    let scDbg = readFile(cDbg / "compile_app.sh").strip()
    let scDbgLines = scDbg.splitLines()
    doAssert scDbgLines.len == 1, "expected single-shot ftlc script, got:\n" & scDbg
    doAssert " -c " notin scDbg, "unexpected -c in single-shot script:\n" & scDbg
    doAssert "-O0" in scDbg, "expected -O0 in ftlc debug script:\n" & scDbg
    doAssert "-O3" notin scDbg, "unexpected -O3 in ftlc debug script:\n" & scDbg

    # Verify generated C has named struct tags (no anonymous `typedef struct {`) and
    # identical unnamed ClP_0 params across moda/modb, and no FIONCLEX/FIOCLEX.
    var sawNamedProcStruct = false
    var sawNamedOpenArrayStruct = false
    for kind, path in walkDir(cDbg):
      if kind == pcFile and path.endsWith(".c"):
        let txt = readFile(path)
        doAssert "FIONCLEX" notin txt and "FIOCLEX" notin txt,
          "unexpected FIONCLEX/FIOCLEX in " & path
        doAssert "typedef struct {\n" notin txt,
          "unexpected anonymous typedef struct in " & path
        if "typedef struct tyProc__" in txt:
          sawNamedProcStruct = true
          doAssert "alpha_p0" notin txt.split("typedef struct tyProc__")[1].split("}")[0]
          doAssert "beta_p0" notin txt.split("typedef struct tyProc__")[1].split("}")[0]
        if "typedef struct tyOpenArray__" in txt:
          sawNamedOpenArrayStruct = true
    doAssert sawNamedProcStruct, "expected named tyProc__ struct typedef"
    doAssert sawNamedOpenArrayStruct, "expected named tyOpenArray__ struct typedef"

    # 2. Release build (-O3) and Size build (-Os)
    let cRel = workDir / "cache_rel"
    let (oRel, rcRel) = runNim(@[
      "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
      "--noNimblePath", "--hints:off", "--cc:ftlc", "-d:release",
      "--nimcache:" & cRel, app
    ])
    doAssert rcRel == 0, "ftlc release compileOnly failed:\n" & oRel
    let scRel = readFile(cRel / "compile_app.sh").strip()
    doAssert "-O3" in scRel and "-O0" notin scRel

    let cSize = workDir / "cache_size"
    let (oSize, rcSize) = runNim(@[
      "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
      "--noNimblePath", "--hints:off", "--cc:ftlc", "--opt:size",
      "--nimcache:" & cSize, app
    ])
    doAssert rcSize == 0, "ftlc size compileOnly failed:\n" & oSize
    let scSize = readFile(cSize / "compile_app.sh").strip()
    doAssert "-Os" in scSize and "-O0" notin scSize

    # 3. Separate-compile escape hatch (-d:ftlcSeparateCompile)
    let cSep = workDir / "cache_sep"
    let (oSep, rcSep) = runNim(@[
      "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
      "--noNimblePath", "--hints:off", "--cc:ftlc", "-d:ftlcSeparateCompile",
      "--nimcache:" & cSep, app
    ])
    doAssert rcSep == 0, "ftlc separate compileOnly failed:\n" & oSep
    let scSep = readFile(cSep / "compile_app.sh").strip()
    doAssert scSep.splitLines().len > 1 and " -c " in scSep

    # 4. WASI wasm32 + wasm64 reactor auto-exports & flag-order independence
    let wSrc = workDir / "reactor.nim"
    writeFile(wSrc, """
static:
  doAssert defined(ftlc)
  doAssert defined(wasi)
var bias = 10'i32
proc add_bias*(x: int32): int32 {.exportc, dynlib.} = x + bias
""")
    for cfg in [
      (name: "w32_cc_first", flags: @["--cc:ftlc", "--os:wasi"], exe: "ftlc-wasm32-wasi"),
      (name: "w32_os_first", flags: @["--os:wasi", "--cc:ftlc"], exe: "ftlc-wasm32-wasi"),
      (name: "w64_reactor", flags: @["--cc:ftlc", "--os:wasi", "--cpu:wasm64"], exe: "ftlc-wasm64-wasi"),
    ]:
      let cW = workDir / ("cache_" & cfg.name)
      let (oW, rcW) = runNim(@[
        "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
        "--noNimblePath", "--hints:off", "-d:wasiReactor", "-d:wasiStackSize:524288",
        "--nimcache:" & cW
      ] & cfg.flags & @[wSrc])
      doAssert rcW == 0, cfg.name & " failed:\n" & oW
      let scW = readFile(cW / "compile_reactor.sh").strip()
      doAssert cfg.exe in scW, "expected " & cfg.exe & " in:\n" & scW
      doAssert "-mexec-model=reactor" in scW
      doAssert "-Wl,-z,stack-size=524288" in scW
      doAssert "--target=" notin scW
      doAssert "--sysroot=" notin scW
      doAssert "--skip-wit-component" notin scW
      let reactorC = readFile(cW / "@mreactor.nim.c")
      doAssert """__attribute__((export_name("add_bias")))""" in reactorC
      doAssert """__attribute__((export_name("NimMain")))""" in reactorC

    # 5. Live end-to-end compile+run if `ftlc` is installed on PATH
    if findExe("ftlc").len > 0:
      let liveBin = workDir / "app_live"
      let cLive = workDir / "cache_live"
      let (oL, rcL) = runNim(@[
        "c", "--skipUserCfg", "--skipParentCfg", "--noNimblePath", "--hints:off",
        "--cc:ftlc", "--nimcache:" & cLive, "-o:" & liveBin, app
      ])
      doAssert rcL == 0, "live ftlc build failed:\n" & oL
      let (rOut, rRc) = execCmdEx(quoteShell(liveBin))
      doAssert rRc == 0 and rOut.strip() == "ftlc_native_ok", "live run failed: " & rOut
  finally:
    removeDir(workDir)

testFtlcMetadata()
testFtlcCodegenAndScripts()
echo "ftlc backend tests passed"
