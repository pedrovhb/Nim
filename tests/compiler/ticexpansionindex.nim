discard """
  joinable: false
"""

import std/[assertions, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let root = createTempDir("nim_ic_expansion_", "")
let output = root / "app".addFileExt(ExeExt)
let main = root / "main.nim"
let producer = root / "producer.nim"
let ops = root / "ops.nim"

proc change(op: string) =
  writeFile(producer, """
import ops
proc helper(x: int): int = $1(x)
proc value*(x: int): int = helper(x)
template scale*(x: int): int = x * 2
""" % [op])

proc invoke(command, flag: string): string =
  let c = execCmdEx(quoteShellCommand([nim, command, "--hints:off", "--warnings:off",
    "--skipUserCfg", "--skipParentCfg", "--nimcache:" & root / "cache",
    "--out:" & output, flag, main]))
  doAssert c.exitCode == 0, c.output
  result = c.output

proc build(expected: string; recheck: bool) =
  let log = invoke("c", "--ic:on")
  doAssert ("consumer checked" in log) == recheck, log
  let r = execCmdEx(quoteShell(output))
  doAssert r.exitCode == 0 and r.output.strip == expected, r.output

proc checkDefinition(op: string; line: int) =
  let response = invoke("track", "--def:" & producer & ",2,28")
  doAssert "\t" & op & "\t\t" in response and "ops.nim\t" & $line & "\t" in response, response

try:
  writeFile(ops, "template first*(x: int): int = x + 1\ntemplate second*(x: int): int = x + 2\n")
  const source = """
import producer
static: echo "consumer checked"
var x = 5
echo value(scale(x))
"""
  writeFile(main, source)
  change("first")
  build("11", true)
  checkDefinition("first", 1)
  change("second")
  # The index must change without making a structural reader recheck.
  build("12", false)
  checkDefinition("second", 2)
  doAssert "producer.nim\t2\t" in invoke("track", "--usages:" & ops & ",2,11")
  doAssert "producer.nim\t2\t" notin invoke("track", "--usages:" & ops & ",1,11")

  # VM evaluation consumes the private implementation as well.
  writeFile(main, source & "const folded = value(3)\necho folded\n")
  build("12\n5", true)
  change("first")
  build("11\n4", true)
finally:
  removeDir(root)
