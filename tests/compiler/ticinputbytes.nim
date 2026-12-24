discard """
  joinable: false
"""

import std/[assertions, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let root = createTempDir("nim_ic_inputs_", "")
let output = root / "app".addFileExt(ExeExt)
let main = root / "main.nim"
let resource = root / "value.txt"
let part = root / "part.nim"

proc build(expected: string; fail = false; warm = false) =
  let c = execCmdEx(quoteShellCommand([nim, "c", "--ic:on", "--hints:off", "--warnings:off",
    "--skipUserCfg", "--skipParentCfg", "--nimcache:" & root / "cache", "--out:" & output, main]))
  if fail:
    doAssert c.exitCode == 1 and expected in c.output, c.output
  else:
    doAssert c.exitCode == 0, c.output
    if warm: doAssert "checked main" notin c.output, c.output
    let r = execCmdEx(quoteShell(output))
    doAssert r.exitCode == 0 and r.output.strip == expected, r.output

proc replacePreservingTime(file, content: string) =
  let stamp = getLastModificationTime(file)
  writeFile(file, content)
  setLastModificationTime(file, stamp)

try:
  writeFile(resource, "A")
  writeFile(part, "const n = 1\n")
  writeFile(root / "dep.nim", "const x* = 2\n")
  writeFile(root / "alt.nim", "const x* = 3\n")
  const source = """
import dep
include part
static: echo "checked main"
const label = staticRead("value.txt")
echo label, n, x
"""
  writeFile(main, source)
  build("A12")
  build("A12", warm = true)
  replacePreservingTime(part, "const n = 4\n")
  build("A42")
  replacePreservingTime(main, source.replace("import dep", "import alt"))
  build("A43")
  replacePreservingTime(resource, "B")
  build("B43")
  removeFile(resource)
  build("cannot open file: value.txt", fail = true)
  build("cannot open file: value.txt", fail = true)
  writeFile(resource, "C")
  build("C43")
  build("C43", warm = true)
finally:
  removeDir(root)
