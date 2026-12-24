discard """
  joinable: false
"""

import std/[assertions, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let root = createTempDir("nim_ic_config_", "")
let output = root / "app".addFileExt(ExeExt)
let project = root / "main.nim"
let config = root / "nim.cfg"

proc check(expected: string) =
  let c = execCmdEx(quoteShellCommand([nim, "c", "--ic:on", "--skipUserCfg",
    "--skipParentCfg", "--hints:off", "--warnings:off", "--nimcache:" & root / "cache",
    "--out:" & output, project]))
  doAssert c.exitCode == 0, c.output
  let r = execCmdEx(quoteShell(output))
  doAssert r.exitCode == 0 and r.output.strip == expected, r.output

try:
  writeFile(project, "echo defined(optionA), \" \", defined(optionB)\n")
  check("false false")
  writeFile(config, "-d:optionA\n")
  check("true false")
  let time = getLastModificationTime(config)
  writeFile(config, "-d:optionB\n")
  setLastModificationTime(config, time)
  check("false true")
  removeFile(config)
  check("false false")

  # A newly created .nimcfg takes priority over a previously loaded .nim.cfg.
  writeFile(root / "main.nim.cfg", "-d:optionA\n")
  check("true false")
  writeFile(root / "main.nimcfg", "-d:optionB\n")
  check("false true")
  removeFile(root / "main.nimcfg")
  removeFile(root / "main.nim.cfg")

  writeFile(root / "config.nims", """
if getEnv("NIM_TEST_IC_CONFIG") == "yes":
  switch("define", "optionA")
""")
  for value in ["no", "yes", "no"]:
    putEnv("NIM_TEST_IC_CONFIG", value)
    check(if value == "yes": "true false" else: "false false")
finally:
  removeDir(root)
