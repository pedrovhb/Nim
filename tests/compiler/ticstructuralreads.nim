discard """
  joinable: false
"""

import std/[assertions, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let dir = createTempDir("nim_ic_structure_", "")
let output = dir / "app".addFileExt(ExeExt)
let main = dir / "main.nim"

proc producer(delta, factor: int) =
  writeFile(dir / "producer.nim", """
proc helper(x: int): int = x + $1
proc value*(x: int): int = helper(x)
template scale*(x: int): int = x * $2
""" % [$delta, $factor])

proc build(expected: string; recheck = true) =
  let c = execCmdEx(quoteShellCommand([nim, "c", "--ic:on", "--hints:off", "--warnings:off",
    "--skipUserCfg", "--skipParentCfg", "--nimcache:" & dir / "cache", "--out:" & output, main]))
  doAssert c.exitCode == 0, c.output
  doAssert ("consumer checked" in c.output) == recheck, c.output
  let r = execCmdEx(quoteShell(output))
  doAssert r.exitCode == 0 and r.output.strip == expected, r.output

try:
  const consumer = """
import producer
static: echo "consumer checked"
var x = 5
echo value(scale(x))
"""
  writeFile(main, consumer)
  producer(1, 2)
  build("11")
  producer(2, 2)
  build("12", recheck = false)
  producer(2, 3)
  build("17")

  # The same module now contributes both a template and a VM-read body.
  # Only the stronger dependency can keep the folded constant up to date.
  writeFile(main, consumer & "const folded = value(5)\necho folded\n")
  build("17\n7")
  producer(4, 3)
  build("19\n9")

  # An explicit hidden import observes the entire module.
  writeFile(main, consumer.replace("import producer", "import producer {.all.}") &
    "echo helper(x)\n")
  build("19\n9")
  producer(6, 3)
  build("21\n11")
finally:
  removeDir(dir)
