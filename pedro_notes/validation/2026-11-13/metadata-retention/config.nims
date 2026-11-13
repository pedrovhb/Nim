## Scratch source-selection controls; no checked-out compiler file is changed.
import std/[os, strutils]

const repoRoot = currentSourcePath().parentDir.parentDir.parentDir.parentDir.parentDir
const variant = when defined(vmAllCycles): "all"
                elif defined(vmCycleContexts): "contexts"
                elif defined(vmCycleTypesOnly): "types"
                else: "ast"
const overlayRoot = repoRoot / ".build" / "metadata-retention" / variant

switch("path", repoRoot)
when defined(vmCycleProbe):
  let source = readFile(repoRoot / "compiler" / "astdef.nim")
  var patched = source.replace("TSym* {.compilerAcyclic.} = object", "TSym* {.acyclic.} = object")
    .replace("TType* {.compilerAcyclic.} = object", "TType* {.acyclic.} = object")
    .replace("TNode*{.final, compilerAcyclic.} = object", "TNode*{.final, acyclic.} = object")
    .replace("TScope* {.compilerAcyclic.} = object", "TScope* {.acyclic.} = object")
  patched = patched.replace("TSym* {.acyclic.} = object", "TSym* = object")
    .replace("TType* {.acyclic.} = object", "TType* = object")
  when not defined(vmCycleTypesOnly):
    patched = patched.replace("TNode*{.final, acyclic.} = object", "TNode*{.final.} = object")
      .replace("TScope* {.acyclic.} = object", "TScope* = object")
  doAssert source != patched, "the recorded upstream annotations have changed"
  mkDir(overlayRoot)
  writeFile(overlayRoot / "astdef.nim", patched)
  patchFile("compiler", "astdef", overlayRoot / "astdef.nim")
  switch("path", repoRoot / "compiler")
  when defined(vmCycleContexts):
    var modules = @["modulegraphs", "semdata"]
    when defined(vmAllCycles):
      modules.add ["options", "layeredtable", "btrees", "vmdef", "idents"]
    for module in modules:
      let original = readFile(repoRoot / "compiler" / (module & ".nim"))
      let redirected = original.replace("{.acyclic.}", "")
        .replace("../dist/checksums/src/checksums/md5", "\"" & repoRoot / "dist/checksums/src/checksums/md5" & "\"")
        .replace("\"../dist/", "\"" & repoRoot / "dist" & "/")
      writeFile(overlayRoot / (module & ".nim"), redirected)
      patchFile("compiler", module, overlayRoot / (module & ".nim"))
