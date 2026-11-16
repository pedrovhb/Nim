import std/os
doAssert cmpPaths("alpha", "alpha") == 0
doAssert cmpPaths("alpha", "beta") < 0
doAssert cmpPaths("beta", "alpha") > 0
doAssert cmpPaths("one/../two", "two") == 0
when FileSystemCaseSensitive:
  doAssert cmpPaths("Alpha", "alpha") < 0
else:
  doAssert cmpPaths("Alpha", "alpha") == 0
let observedCwd* = getCurrentDir()
doAssert absolutePath("child") == observedCwd / "child"
let observedEnv* = getEnv("NIM_COMPILERAPI_PATH_TEST", "missing")
echo "path controls passed"
