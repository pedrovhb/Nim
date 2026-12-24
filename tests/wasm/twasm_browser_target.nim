discard """
  output: "wasm_browser target tests passed"
  joinable: false
"""

import "../../compiler" / platform
import std/[os, osproc, strutils]

const nimExe = getCurrentCompilerExe()

proc testWasmBrowserPreset() =
  doAssert nameToOS("wasm_browser") == osWasmBrowser
  doAssert nameToOS("wasmbrowser") == osWasmBrowser
  doAssert nameToOS("WasmBrowser") == osWasmBrowser
  doAssert OS[osWasmBrowser].name == "WasmBrowser"
  doAssert OS[osWasmBrowser].exeExt == ".wasm"
  doAssert ospPosix notin OS[osWasmBrowser].props

  let workDir = getTempDir() / ("nim_wasmbrowser_test_" & $getCurrentProcessId())
  createDir(workDir)
  try:
    for osFlag in ["--os:wasm_browser", "--os:wasmbrowser"]:
      let tag = osFlag.replace("--os:", "")
      let srcPath = workDir / ("mod_" & tag & ".nim")
      let cacheDir = workDir / ("cache_" & tag)
      writeFile(srcPath, """
import std/math

static:
  doAssert hostOS == "wasmbrowser"
  doAssert hostCPU == "wasm32"
  doAssert defined(wasm_browser)
  doAssert defined(wasmbrowser)
  doAssert defined(wasm)
  doAssert defined(wasm32)
  doAssert defined(noSignalHandler)
  doAssert defined(useMalloc)
  doAssert not defined(posix)
  doAssert not defined(wasi)
  doAssert not compileOption("threads")

proc vec_norm*(n: cint): cdouble {.exportc, dynlib.} =
  var xs = newSeq[float64](int(n))
  var acc = 0.0
  for i in 0 ..< xs.len:
    xs[i] = float64(i + 1)
    acc += xs[i] * xs[i]
  result = cdouble(sqrt(acc))
""")
      let args = @[
        "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
        "--noNimblePath", "--hints:off", osFlag, "--mm:arc", "-d:release",
        "--nimcache:" & cacheDir, srcPath
      ]
      let (output, rc) = execCmdEx(quoteShell(nimExe) & " " & quoteShellCommand(args))
      doAssert rc == 0, osFlag & " compileOnly failed:\n" & output
      let script = readFile(cacheDir / ("compile_mod_" & tag & ".sh"))
      doAssert "-nostdlib" in script, "expected -nostdlib in:\n" & script
      doAssert "-Wl,--no-entry" in script
      doAssert "-Wl,--gc-sections" in script
      doAssert "-Wl,--export-dynamic" in script
      doAssert "-Wl,--export-memory" in script
      doAssert "-ldl" notin script
      let ccode = readFile(cacheDir / ("@mmod_" & tag & ".nim.c"))
      doAssert "int main(" notin ccode
      for kind, path in walkDir(cacheDir):
        if kind == pcFile and path.endsWith(".c"):
          let ctext = readFile(path)
          doAssert "<signal.h>" notin ctext, "unexpected <signal.h> in " & path
          doAssert "<sys/mman.h>" notin ctext, "unexpected <sys/mman.h> in " & path
  finally:
    removeDir(workDir)

testWasmBrowserPreset()
echo "wasm_browser target tests passed"
