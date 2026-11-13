import std/os

const HelperDirectory = currentSourcePath().parentDir

proc installPatch*() =
  when defined(explicitPatchAnchor):
    patchFile("stdlib", "math", HelperDirectory / "replacement_math.nim")
  else:
    patchFile("stdlib", "math", "replacement_math")
