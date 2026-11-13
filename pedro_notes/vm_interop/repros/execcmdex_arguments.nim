import std/[os, osproc, strtabs, strutils]

proc observe(): tuple[directory, input, environment: string] =
  result.directory = execCmdEx(
    "pwd", workingDir = currentSourcePath.parentDir).output.strip
  result.input = execCmdEx("cat", input = "payload").output
  result.environment = execCmdEx(
    "printf '%s' \"$NIM_GUIDE_VM_VALUE\"",
    env = newStringTable({"NIM_GUIDE_VM_VALUE": "provided"})).output

const AtCompileTime = observe()
let atRuntime = observe()
echo "compile-time: ", AtCompileTime
echo "runtime:      ", atRuntime
