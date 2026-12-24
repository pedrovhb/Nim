discard """
  joinable: false
"""

import std/[assertions, envvars, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let root = createTempDir("nim_ic_env_", "")
let output = root / "app".addFileExt(ExeExt)

proc check(expected: string; cold = false) =
  let c = execCmdEx(quoteShellCommand([nim, "c", "--ic:on", "--skipUserCfg",
    "--skipParentCfg", "--hints:off", "--warnings:off", "--nimcache:" & root / "cache",
    "--out:" & output, root / "main.nim"]))
  doAssert c.exitCode == 0, c.output
  doAssert ("runtime checked" in c.output) == cold, c.output
  let r = execCmdEx(quoteShell(output))
  doAssert r.exitCode == 0 and r.output.strip == expected, r.output

try:
  writeFile(root / "observed.nim", """
import std/envvars
proc observe(): string {.compileTime.} = getEnv("NIM_IC_TEST_KEY", "absent")
const saved* = observe()
""")
  writeFile(root / "presence.nim", """
import std/envvars
const present* = existsEnv("NIM_IC_TEST_KEY")
""")
  writeFile(root / "runtime.nim", """
import std/envvars
static: echo "runtime checked"
proc current*(): string = getEnv("NIM_IC_TEST_KEY", "absent")
""")
  writeFile(root / "main.nim", """
import observed, presence, runtime
echo saved, " ", present, " ", current()
""")
  delEnv("NIM_IC_TEST_KEY")
  check("absent false absent", cold = true)
  putEnv("NIM_IC_TEST_KEY", "one")
  check("one true one")
  putEnv("NIM_IC_TEST_KEY", "two")
  check("two true two")
  delEnv("NIM_IC_TEST_KEY")
  check("absent false absent")
finally:
  removeDir(root)
