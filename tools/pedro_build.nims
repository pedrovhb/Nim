## Local self-hosted build for Pedro's fork. Run with `mise run build`.
import std/[os, strutils]

const
  root = currentSourcePath().parentDir.parentDir
  work = "build/pedro-local"
  stage1 = "bin/nim-local-stage1"
  candidate = "bin/nim-local"
  runner = work / "testament"
  common = @["--skipUserCfg", "--skipParentCfg", "--noNimblePath", "--hints:off"]
  smoke = """
import std/[compilesettings, strutils]
doAssert "nim".toUpperAscii == "NIM"
echo querySetting(SingleValueSetting.libPath)
"""

proc run(name: string; args: openArray[string]; input = ""): string {.discardable.} =
  let command = quoteShellCommand(args)
  # NimScript runs gorgeEx relative to this script in tools/.
  let (output, status) = gorgeEx("cd " & quoteShell(root) & " && " & command, input)
  let log = work / (name & ".log")
  writeFile(log, command & "\n" & output & "\n")
  if status != 0:
    echo command
    for line in output.splitLines:
      if not line.startsWith("PASS:"): echo line
    quit("See " & log, QuitFailure)
  result = output.strip

proc build(compiler, name, src, dest: string) =
  echo "Building ", dest, " with ", compiler
  run(name, @[compiler, "c"] & common & @["-d:release", "--mm:orc",
    "--parallelBuild:8", "--lib:lib", "--nimcache:" & work / (name & "-cache"),
    "--out:" & dest, src])

proc selections(): seq[string] =
  # `nim e` includes the compiler switches and script name in argv.
  let args = commandLineParams()
  for i, arg in args:
    if arg.endsWith(".nims") and absolutePath(arg) == currentSourcePath():
      return args[i+1..^1]
  quit("Run this script with mise run build", QuitFailure)

proc main() =
  let tests = selections()
  cd root
  for test in tests:
    let isFile = test.endsWith(".nim") and fileExists(test) and
      "/tests/" in absolutePath(test).parentDir
    let isCategory = test notin ["", ".", ".."] and test == test.lastPathPart and
      dirExists("tests" / test)
    if not (isFile or isCategory):
      quit("Expected tests/<category>/<file>.nim or a category name, got " & test, QuitFailure)

  mkDir work
  build(getCurrentCompilerExe(), "stage1", "compiler/nim.nim", stage1)
  build(stage1, "stage2", "compiler/nim.nim", candidate)

  echo "Checking ", candidate, " and running a native smoke test"
  run("check", @[candidate, "check"] & common & @["-"], smoke)
  let lib = run("smoke", @[candidate, "c", "-r"] & common &
    @["--nimcache:" & work / "smoke-cache", "--out:" & work / "smoke", "-"], smoke)
  if lib != root / "lib":
    quit("Expected " & root / "lib" & " from the smoke test, got " & lib, QuitFailure)

  if tests.len > 0:
    build(candidate, "testament", "testament/testament.nim", runner)
    # Give the native loader access to nix-ld's OpenSSL for Testament.
    let nixLibs = getEnv("NIX_LD_LIBRARY_PATH")
    if nixLibs.len > 0:
      let libs = getEnv("LD_LIBRARY_PATH")
      putEnv("LD_LIBRARY_PATH", if libs.len == 0: nixLibs else: libs & PathSep & nixLibs)
    for i, test in tests:
      echo "Testing ", test
      let action = if fileExists(test): "r" else: "cat"
      let report = run("test-" & $i, [runner, "--nim:" & absolutePath(candidate),
        "--colors:off", "--backendLogging:off", action, test])
      var passed, skipped: int
      for line in report.splitLines:
        if line.startsWith("PASS:"): inc passed
        elif line.startsWith("SKIP:"): inc skipped
      if passed + skipped == 0:
        quit("Testament found no tests for " & test, QuitFailure)
      echo "  ", passed, " passed, ", skipped, " skipped"
  echo "Ready to use ", candidate

main()
