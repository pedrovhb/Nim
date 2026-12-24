discard """
  output: "wasip2 target tests passed"
  joinable: false
"""

import "../../compiler" / platform
import std/[os, osproc, strutils]

const nimExe = getCurrentCompilerExe()

proc testWasip2Preset() =
  doAssert nameToOS("wasip2") == osWasi
  doAssert nameToOS("WasiP2") == osWasi

  let workDir = getTempDir() / ("nim_wasip2_test_" & $getCurrentProcessId())
  createDir(workDir)
  try:
    let srcPath = workDir / "app.nim"
    let cacheDir = workDir / "cache"
    writeFile(srcPath, """
import std/[math, strutils, sequtils]

static:
  doAssert hostOS == "wasi"
  doAssert hostCPU == "wasm32"
  doAssert defined(wasip2)
  doAssert defined(wasi)
  doAssert defined(wasm)
  doAssert defined(wasm32)
  doAssert defined(noSignalHandler)
  doAssert not compileOption("threads")

var vals = @[1.0, 2.0, 3.0, 4.0]
let s = vals.mapIt(sqrt(it * it)).foldl(a + b)
echo "wasip2_sum=", formatFloat(s, ffDecimal, 1)
""")
    let args = @[
      "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
      "--noNimblePath", "--hints:off", "--os:wasip2", "--mm:arc", "-d:release",
      "--nimcache:" & cacheDir, srcPath
    ]
    let (output, rc) = execCmdEx(quoteShell(nimExe) & " " & quoteShellCommand(args))
    doAssert rc == 0, "wasip2 compileOnly failed:\n" & output
    let script = readFile(cacheDir / "compile_app.sh")
    doAssert "--target=wasm32-wasip2" in script, "expected --target=wasm32-wasip2 in:\n" & script
    doAssert "-ldl" notin script
    for kind, path in walkDir(cacheDir):
      if kind == pcFile and path.endsWith(".c"):
        let ctext = readFile(path)
        doAssert "<signal.h>" notin ctext, "unexpected <signal.h> in " & path
        doAssert "posix_spawnp" notin ctext, "unexpected posix_spawnp in " & path

    # Ensure --cpu:wasm64 override works with --os:wasip2 in either flag order
    let src64 = workDir / "app64.nim"
    let cache64 = workDir / "cache64"
    writeFile(src64, """
static:
  doAssert hostCPU == "wasm64"
  doAssert defined(wasip2)
  doAssert defined(wasm)
echo "ok64"
""")
    for order in [@["--os:wasip2", "--cpu:wasm64"], @["--cpu:wasm64", "--os:wasip2"]]:
      let a64 = @[
        "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
        "--noNimblePath", "--hints:off", "--nimcache:" & cache64
      ] & order & @[src64]
      let (o64, rc64) = execCmdEx(quoteShell(nimExe) & " " & quoteShellCommand(a64))
      doAssert rc64 == 0, "wasip2 wasm64 failed:\n" & o64
      let sc64 = readFile(cache64 / "compile_app64.sh")
      doAssert "--target=wasm64-wasip2" in sc64
  finally:
    removeDir(workDir)

testWasip2Preset()
echo "wasip2 target tests passed"
