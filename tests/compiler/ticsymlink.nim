discard """
  joinable: false
  disabled: "windows"
"""

import std/[assertions, compilesettings, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let dir = createTempDir("nim_ic_symlink_", "")
let cache = dir / "cache"
let output = dir / "program"

proc build(expected: string; linkedLib = false) =
  var args = @[nim, "c", "--ic:on", "--skipUserCfg",
    "--skipParentCfg", "--hints:off", "--warnings:off", "--nimcache:" & cache,
    "--out:" & output]
  if linkedLib: args.add "--lib:" & dir / "lib"
  args.add dir / "main.nim"
  let c = execCmdEx(quoteShellCommand(args))
  doAssert c.exitCode == 0, c.output
  let r = execCmdEx(quoteShell(output))
  doAssert r.exitCode == 0 and r.output.strip == expected, r.output

try:
  createDir(dir / "vendor")
  createSymlink(dir / "vendor", dir / "view")
  writeFile(dir / "vendor/helper.nim", "proc num*(): int = 41\n")
  writeFile(dir / "vendor/answer.nim", "import helper\nproc answer*(): int = num() + 1\n")
  writeFile(dir / "main.nim", "import view/answer\necho answer()\n")
  build("42")
  writeFile(dir / "view/helper.nim", "proc num*(): int = 51\n")
  build("52")
  build("52")
  createSymlink(querySetting(SingleValueSetting.libPath), dir / "lib")
  build("52", linkedLib = true)
finally:
  removeDir(dir)
