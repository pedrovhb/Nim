discard """
  joinable: false
  matrix: "-d:nimVmProcessInput; -d:nimVmProcessWorkingDir; -d:nimVmProcessCombined"
"""

when defined(nimVmProcessHelper):
  import std/[os, strutils, syncio]

  echo readFile("marker.txt")
  let data = stdin.readAll()
  echo data.len
  stdout.write(data)
  if paramCount() > 0:
    quit(parseInt(paramStr(1)))

elif defined(nimVmProcessProbe):
  import std/[assertions, os, osproc]

  const
    processHelper {.strdefine.} = ""
    processWorkDir {.strdefine.} = ""

  proc checkArguments() =
    let command = quoteShell(processHelper)
    doAssert execCmdEx(command) == ("parent\n0\n", 0)
    doAssert execCmdEx(command, workingDir = "", input = "") ==
      ("parent\n0\n", 0)

    when defined(nimVmProcessInput):
      doAssert execCmdEx(command, input = "first\nsecond\n") ==
        ("parent\n13\nfirst\nsecond\n", 0)
    elif defined(nimVmProcessWorkingDir):
      doAssert execCmdEx(command, workingDir = processWorkDir) ==
        ("child\n0\n", 0)
    elif defined(nimVmProcessCombined):
      doAssert execCmdEx(command & " 7", options = {},
        workingDir = processWorkDir, input = "payload") ==
        ("child\n7\npayload\n", 7)

  static: checkArguments()
  checkArguments()

else:
  import std/[assertions, os, osproc, tempfiles]

  const
    nim = getCurrentCompilerExe()
    source = currentSourcePath()
    testCase =
      when defined(nimVmProcessInput): "nimVmProcessInput"
      elif defined(nimVmProcessWorkingDir): "nimVmProcessWorkingDir"
      else: "nimVmProcessCombined"

  let directory = createTempDir("nim_vm_process_", "")
  let parent = directory / "parent"
  let child = directory / "child directory"
  let helper = directory / "process helper".addFileExt(ExeExt)
  let probe = directory / "process probe".addFileExt(ExeExt)
  try:
    createDir(parent)
    createDir(child)
    writeFile(parent / "marker.txt", "parent")
    writeFile(child / "marker.txt", "child")

    let compiledHelper = execCmdEx(quoteShellCommand([
      nim, "c", "--skipUserCfg", "--skipParentCfg", "--hints:off",
      "--nimcache:" & (directory / "helper-cache"), "--out:" & helper,
      "-d:nimVmProcessHelper", source
    ]))
    doAssert compiledHelper.exitCode == 0, compiledHelper.output

    let checked = execCmdEx(quoteShellCommand([
      nim, "c", "-r", "--skipUserCfg", "--skipParentCfg", "--hints:off",
      "--experimental:vmopsDanger",
      "--nimcache:" & (directory / "probe-cache"), "--out:" & probe,
      "-d:nimVmProcessProbe", "-d:" & testCase,
      "-d:processHelper=" & helper, "-d:processWorkDir=" & child, source
    ]), workingDir = parent)
    doAssert checked.exitCode == 0, checked.output
  finally:
    removeDir(directory)
