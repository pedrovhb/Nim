discard """
  joinable: false
"""

import std/[assertions, os, osproc, strutils, tempfiles]

const nim = getCurrentCompilerExe()
let root = createTempDir("nim_ic_header_", "")
let preferred = root / "preferred"
let output = root / "app".addFileExt(ExeExt)

proc build(expected: string; extra = false; reject = false) =
  var args = @[nim, "c", "--ic:on", "--hints:off", "--warnings:off",
    "--skipUserCfg", "--skipParentCfg", "--nimcache:" & root / "cache", "--out:" & output]
  if extra: args.add "--cincludes:" & preferred
  args.add root / "main.nim"
  let c = execCmdEx(quoteShellCommand(args))
  if reject:
    doAssert c.exitCode == 1 and expected in c.output, c.output
    return
  doAssert c.exitCode == 0, c.output
  let r = execCmdEx(quoteShell(output))
  doAssert r.exitCode == 0 and r.output.strip == expected, r.output

proc header(dir: string; value: int) =
  writeFile(dir / "local_value.h", "static int local_value(void) { return " & $value & "; }\n")

try:
  createDir(preferred)
  const source = """
proc value(): cint {.importc: "local_value", header: "local_value.h".}
echo value()
"""
  writeFile(root / "main.nim", source)
  header(root, 1)
  build("1", extra = true)
  let stamp = getLastModificationTime(root / "local_value.h")
  header(root, 2)
  setLastModificationTime(root / "local_value.h", stamp)
  build("2", extra = true)
  # Adding a higher-priority header changes no previously included file.
  header(preferred, 3)
  build("3", extra = true)
  removeFile(preferred / "local_value.h")
  build("2", extra = true)

  # Even angle-bracket lookup includes the project directory.
  let angle = source.replace("local_value.h", "<local_value.h>")
  writeFile(root / "main.nim", angle)
  build("2")
  header(root, 4)
  build("4")

  when defined(posix) and (defined(gcc) or defined(clang)):
    let includeFlag = escape("-I" & quoteShell(preferred))
    writeFile(root / "main.nim", "{.passC: " & includeFlag & ".}\n" & angle)
    header(preferred, 5)
    build("5")
    header(preferred, 6)
    build("6")

    # A project header may appear after a previously successful system lookup.
    writeFile(root / "main.nim", """
var radix {.importc: "FLT_RADIX", header: "<float.h>".}: cint
echo radix
""")
    build("2")
    writeFile(root / "float.h", "#include_next <float.h>\n#undef FLT_RADIX\n#define FLT_RADIX 13\n")
    build("13")
    removeFile(root / "float.h")
    build("2")

  # A macro can introduce a local header after eligibility was decided.
  writeFile(root / "main.nim", """
import std/macros
macro declare(): untyped =
  parseStmt("proc value(): cint {.importc: \"local_value\", header: \"local_value.h\".}")
declare()
echo value()
""")
  build("generated local C header", reject = true)
  build("generated local C header", reject = true)
finally:
  removeDir(root)
