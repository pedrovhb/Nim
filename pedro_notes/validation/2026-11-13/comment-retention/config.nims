import std/[os, strutils]

# Probe-only AST overlay. The canonical compiler source is never changed.
let original = readFile("/bprojs/nim_repo/compiler/ast.nim")
let definitions = readFile("/bprojs/nim_repo/compiler/astdef.nim")
let hasCycleOptIn = "nimCompilerCycleTracking" in definitions
let instrumentation = """

proc commentRetentionProbeStats*(): tuple[entries, bytes: int] =
  result.entries = gconfig.comments.len
  for unusedKey, value in gconfig.comments:
    result.bytes += value.len

proc discardAllCommentsForRetentionProbe*() =
  gconfig.comments = default(typeof(gconfig.comments))
"""
mkDir(".build")
let overlayDir =
  when defined(commentTraceAst):
    if hasCycleOptIn: ".build/cycle-flag-overlay" else: ".build/ast4-overlay"
  else: ".build/normal-overlay"
mkDir(overlayDir)
writeFile(overlayDir / "ast.nim", original & instrumentation)
patchFile("compiler", "ast", overlayDir / "ast.nim")
when defined(commentTraceAst):
  if hasCycleOptIn:
    switch("define", "nimCompilerCycleTracking")
  else:
    let traced = definitions
      .replace("TSym* {.acyclic.} = object", "TSym* = object")
      .replace("TType* {.acyclic.} = object", "TType* = object")
      .replace("TNode*{.final, acyclic.} = object", "TNode*{.final.} = object")
      .replace("TScope* {.acyclic.} = object", "TScope* = object")
    doAssert traced != definitions
    writeFile(overlayDir / "astdef.nim", traced)
    patchFile("compiler", "astdef", overlayDir / "astdef.nim")
switch("path", "/bprojs/nim_repo/compiler")
switch("path", "/bprojs/nim_repo")
