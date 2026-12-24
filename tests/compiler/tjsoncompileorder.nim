discard """
  joinable: false
  targets: "c"
"""

# Exercise JSON replay through the default codegen subprocess.
# Inspect the launch messages rather than the order in which jobs complete.
import std/[algorithm, assertions, json, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let dir = createTempDir("nim_json_order_", "")
let source = dir / "main.nim"
let program = dir / "app".addFileExt(ExeExt)
let manifest = dir / "app.json"

proc build(cmd: string; extra: varargs[string]): string =
  var args = @[nim, cmd, "--skipUserCfg", "--skipParentCfg", "--colors:off",
               "--nimcache:" & dir, "--out:" & program]
  args.add extra
  args.add source
  let p = execCmdEx(quoteShellCommand(args))
  doAssert p.exitCode == 0, p.output
  result = p.output

try:
  writeFile(source, "echo 42\n")
  var linkCommand: string
  for parallel in [1, 2]:
    let log = build("c", "-f", "--spawnCodegen:on", "--listCmd", "--hint:Exec:on",
                    "--hint:CC:on", "--parallelBuild:" & $parallel)
    let plan = parseFile(manifest)
    var jobs: seq[tuple[bytes: BiggestInt, cmd: string]]
    for job in plan["compile"]:
      jobs.add (getFileSize(job[0].getStr), job[1].getStr)
    doAssert jobs.len > 1
    if parallel == 1:
      linkCommand = plan["linkcmd"].getStr
    else:
      doAssert plan["linkcmd"].getStr == linkCommand
      jobs.sort(proc (a, b: typeof(jobs[0])): int = cmp(b.bytes, a.bytes))
    var start = 0
    for job in jobs:
      let at = log.find(job.cmd, start)
      doAssert at >= 0, log
      start = at + job.cmd.len
    let p = execCmdEx(quoteShell(program))
    doAssert p.exitCode == 0 and p.output.strip == "42", p.output
finally:
  removeDir(dir)
