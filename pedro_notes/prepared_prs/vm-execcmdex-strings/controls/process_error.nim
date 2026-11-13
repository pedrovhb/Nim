import std/[assertions, os, osproc]

const missing = currentSourcePath().parentDir / "directory-does-not-exist"

proc runCommand() =
  discard execCmdEx(quoteShell(getCurrentCompilerExe()) & " --version",
                    workingDir = missing)

when defined(runtimeControl):
  var raised = false
  try:
    runCommand()
  except OSError:
    raised = true
  doAssert raised
else:
  static: runCommand()
