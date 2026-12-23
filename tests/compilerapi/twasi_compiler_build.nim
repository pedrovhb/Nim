discard """
  output: "wasi compiler build tests passed"
  joinable: false
"""

import std/[os, osproc, strutils]

const
  nimExe = getCurrentCompilerExe()
  repoRoot = currentSourcePath().parentDir.parentDir.parentDir

proc checkCompilerWasiBuild(workDir, name, relSource: string; extraArgs: openArray[string]): tuple[script, allC: string] =
  let cacheDir = workDir / ("cache_" & name)
  var args = @[
    "c", "--compileOnly", "--genScript", "--skipUserCfg", "--skipParentCfg",
    "--noNimblePath", "--hints:off", "--os:wasi",
    "--path:" & repoRoot,
    "--path:" & (repoRoot / "dist/checksums/src"),
    "--nimcache:" & cacheDir
  ]
  for a in extraArgs: args.add a
  args.add (repoRoot / relSource)
  let (output, exitCode) = execCmdEx(quoteShell(nimExe) & " " & quoteShellCommand(args))
  doAssert exitCode == 0, "Failed for " & name & ":\n" & output

  let stem = splitFile(relSource).name
  result.script = readFile(cacheDir / ("compile_" & stem & ".sh"))
  result.allC = ""
  for kind, path in walkDir(cacheDir):
    if kind == pcFile and path.endsWith(".c"):
      result.allC.add readFile(path)

let workDir = getTempDir() / ("nim_wasi_compiler_build_" & $getCurrentProcessId())
createDir(workDir)
try:
  # 1. compiler/gorgeimpl.nim under compiler/nim.cfg strict ProveInit + -d:nimNoVmProcesses
  let gorgeRes = checkCompilerWasiBuild(workDir, "gorgeimpl", "compiler/gorgeimpl.nim",
    ["-d:nimNoVmProcesses", "--noMain:on"])
  doAssert "-pthread" notin gorgeRes.script
  doAssert "--target=wasm32-wasip2" in gorgeRes.script
  doAssert "-mexec-model=reactor" in gorgeRes.script

  # 2. compiler/ic/sharedcounters.nim emits no flock(2) or <sys/file.h> on WASI
  let scRes = checkCompilerWasiBuild(workDir, "sharedcounters", "compiler/ic/sharedcounters.nim",
    ["--noMain:on"])
  doAssert "-pthread" notin scRes.script
  doAssert "<sys/file.h>" notin scRes.allC
  doAssert "flock(" notin scRes.allC
finally:
  removeDir(workDir)

echo "wasi compiler build tests passed"
