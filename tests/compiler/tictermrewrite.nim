discard """
  joinable: false
"""

import std/[assertions, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let dir = createTempDir("nim_ic_rewrites_", "")
let source = dir / "rewrite.nim"
let output = dir / "app".addFileExt(ExeExt)

proc build(expected: string; patterns = "on"; enable = false) =
  var args = @[nim, "c", "--ic:on", "--skipUserCfg",
    "--skipParentCfg", "--hints:off", "--warnings:off", "--patterns:" & patterns,
    "--nimcache:" & dir / "cache", "--out:" & output]
  if enable: args.add "-d:rewriteOn"
  args.add dir / "main.nim"
  let c = execCmdEx(quoteShellCommand(args))
  doAssert c.exitCode == 0, c.output
  let r = execCmdEx(quoteShell(output))
  doAssert r.exitCode == 0 and r.output.strip == expected, r.output

try:
  writeFile(dir / "main.nim", "import rewrite\nvar v = 2\necho v + v\n")
  writeFile(source, """
when defined(rewriteOn) and not defined(js):
  template doubled*{x + x}(x: int): int = x * 3
""")
  build("4")
  var modular = false
  for artifact in walkDirRec(dir / "cache"):
    if artifact.endsWith(".s.bif"): modular = true
  doAssert modular
  build("6", enable = true)
  build("4")
  writeFile(source, """
import std/macros
macro doubled*{x + x}(x: int): untyped =
  result = quote do: `x` * 3
""")
  build("6")
  writeFile(source, readFile(source).replace("* 3", "* 4"))
  build("8")
  build("4", patterns = "off")
  writeFile(source, "template doubled*{x + x}(x: int): int = x * 5\n")
  build("10")
finally:
  removeDir(dir)
