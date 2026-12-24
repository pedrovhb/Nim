discard """
  joinable: false
"""

import std/[assertions, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let root = createTempDir("nim_ic_static_", "")
let output = root / "app".addFileExt(ExeExt)

proc build(command = "c"): tuple[output: string, exitCode: int] =
  execCmdEx(quoteShellCommand([nim, command, "--ic:on", "--hints:off", "--warnings:off",
    "--skipUserCfg", "--skipParentCfg", "--nimcache:" & root / "cache",
    "--out:" & output, root / "main.nim"]))

proc prepare(n: int) =
  writeFile(root / "producer.nim", """
import std/macros
var count {.compileTime.} = 1
static:
  echo "producer evaluated"
  count = $1
macro number*(): untyped = newLit(count)
""" % [$n])

try:
  writeFile(root / "main.nim", """
import producer
static: doAssert number() == 1
echo number()
""")
  prepare(1)
  for mode in ["c", "ic"]:
    let c = build(mode)
    doAssert c.exitCode == 0 and c.output.count("producer evaluated") == 1, c.output
    doAssert execCmdEx(quoteShell(output)).output.strip == "1"
  prepare(2)
  for attempt in 1..2:
    let c = build()
    doAssert c.exitCode == 1 and "AssertionDefect" in c.output, c.output
    doAssert c.output.count("producer evaluated") == 1, c.output
  prepare(1)
  doAssert build().exitCode == 0

  # No storage declaration is visible until this macro runs in the worker.
  writeFile(root / "producer.nim", """
import std/macros
macro generate(): untyped = parseStmt("var hidden {.compileTime.} = 1")
generate()
macro number*(): untyped = newLit(1)
""")
  for attempt in 1..2:
    let c = build()
    doAssert c.exitCode == 1 and "Compile with --ic:off" in c.output, c.output
finally:
  removeDir(root)
