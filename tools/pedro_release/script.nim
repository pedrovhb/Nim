import std/os

proc cAbs(x: cint): cint {.importc: "abs", cdecl.}
doAssert cAbs(-42) == 42
echo getCurrentDir()
