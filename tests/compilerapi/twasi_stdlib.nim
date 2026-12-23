discard """
  output: "wasi stdlib codegen tests passed"
  joinable: false
"""

import std/[os, osproc, strutils]

const nimExe = getCurrentCompilerExe()

const sampleSrc = """
import std/[os, posix, times, monotimes, sysrand, random, envvars, cmdline, streams, memfiles]

static:
  doAssert hostOS == "wasi"
  doAssert defined(wasi)
  doAssert posix.StatHasNanoseconds
  doAssert sizeof(posix.Time) == 8
  doAssert sizeof(posix.Off) == 8
  doAssert sizeof(posix.Ino) == 8
  doAssert sizeof(posix.Dev) == 8
  doAssert sizeof(posix.Nlink) == 8
  doAssert sizeof(posix.Blkcnt) == 8
  doAssert sizeof(posix.Suseconds) == 8
  doAssert sizeof(posix.Clock) == 8
  doAssert posix.DT_UNKNOWN == 0
  doAssert posix.DT_DIR == 3
  doAssert posix.DT_REG == 4
  doAssert posix.DT_LNK == 7
  doAssert not declared(posix.CLOCK_THREAD_CPUTIME_ID)
  doAssert not declared(posix.CLOCK_PROCESS_CPUTIME_ID)
  doAssert not declared(unsetControlCHook)

proc main() =
  discard getCurrentProcessId()
  discard getAppFilename()
  discard getTime()
  discard getMonoTime()
  discard cpuTime()
  discard urandom(32)
  for k, p in walkDir("."):
    discard (k, p)
  setLastModificationTime("x", fromUnix(1_750_000_000'i64))
  var mf = memfiles.open("x", mode = fmRead)
  for line in lines(mf): discard line
  close(mf)
  let st = newStringStream("ok")
  echo st.readAll()

main()
"""

proc checkCodegen(workDir, name: string; extraArgs: openArray[string]) =
  let srcPath = workDir / (name & ".nim")
  let cacheDir = workDir / ("cache_" & name)
  writeFile(srcPath, sampleSrc)
  var args = @[
    "c", "--compileOnly", "--skipUserCfg", "--skipParentCfg",
    "--noNimblePath", "--hints:off", "--os:wasi",
    "--nimcache:" & cacheDir
  ]
  for a in extraArgs: args.add a
  args.add srcPath
  let (output, exitCode) = execCmdEx(quoteShell(nimExe) & " " & quoteShellCommand(args))
  doAssert exitCode == 0, "Failed for " & name & ":\n" & output

  var sawGetEntropy = false
  var sawClockMonotonic = false
  var cFileCount = 0
  for kind, path in walkDir(cacheDir):
    if kind == pcFile and path.endsWith(".c"):
      inc cFileCount
      let content = readFile(path)
      doAssert "<sys/mman.h>" notin content, "unexpected <sys/mman.h> in " & path
      doAssert "<signal.h>" notin content, "unexpected <signal.h> in " & path
      doAssert "CLOCK_THREAD_CPUTIME_ID" notin content, "unexpected CLOCK_THREAD_CPUTIME_ID in " & path
      if "getentropy" in content: sawGetEntropy = true
      if "CLOCK_MONOTONIC" in content: sawClockMonotonic = true
  doAssert cFileCount > 0
  doAssert sawGetEntropy, "expected getentropy in generated C for " & name
  doAssert sawClockMonotonic, "expected CLOCK_MONOTONIC in generated C for " & name

let workDir = getTempDir() / ("nim_wasi_stdlib_codegen_" & $getCurrentProcessId())
createDir(workDir)
try:
  checkCodegen(workDir, "default_orc", [])
  checkCodegen(workDir, "undef_nosig", ["-u:noSignalHandler"])
  checkCodegen(workDir, "wasm64_orc", ["--cpu:wasm64"])
finally:
  removeDir(workDir)

echo "wasi stdlib codegen tests passed"
