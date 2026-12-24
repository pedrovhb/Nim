discard """
  output: "nimquery warm passed"
  matrix: "--mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments"
"""

import std/[os, options, strutils, compilesettings]
import compiler/[nimquery, pathutils, lineinfos, ast, modulegraphs, msgs]

static:
  doAssert sizeof(TLineInfo) == 8, "TLineInfo must remain 8 bytes"

let stdlib = querySetting(libPath)
let virtDir = getTempDir() / "nimquery_virt_warm"
let baseFile = AbsoluteFile(virtDir / "wbase.nim")
let incFile = AbsoluteFile(virtDir / "winc.nim")
let assetFile = AbsoluteFile(virtDir / "wasset.txt")
let midFile = AbsoluteFile(virtDir / "wmid.nim")
let otherFile = AbsoluteFile(virtDir / "wother.nim")
let leafFile = AbsoluteFile(virtDir / "wleaf.nim")

let sess = newQuerySession(searchPaths = [virtDir], stdlibPath = stdlib)

# 1. Preload stdlib modules
let loadedStd = sess.preloadStdlib(["system", "std/strutils", "std/tables"])
doAssert "system" in loadedStd
doAssert "std/strutils" in loadedStd
doAssert "std/tables" in loadedStd
doAssert sess.graph.systemModule != nil

sess.setOverlay(baseFile, """
proc baseVal*(): int = 10
""")
sess.setOverlay(incFile, """
const IncOffset* = 5
""")
sess.setOverlay(assetFile, "asset-v1")
sess.setOverlay(midFile, """
import wbase
include winc
const AssetData* = staticRead("wasset.txt")
proc midVal*(): int = baseVal() + IncOffset + AssetData.len
""")
sess.setOverlay(otherFile, """
import std/strutils
proc otherTag*(): string = "ok".toUpperAscii()
""")
sess.setOverlay(leafFile, """
import wmid, wother, std/tables
proc leafRun*(): int =
  var t = initTable[string, int]()
  t[otherTag()] = midVal()
  t[otherTag()] + 0
""")

# Cold project check (stdlib already preloaded)
let rCold = sess.checkProject(leafFile)
doAssert rCold.ok, "initial warm project check failed: " & $rCold.errors
let baseIdx = sess.conf.fileInfoIdx(sess.overlay.canonicalize(baseFile))
let midIdx = sess.conf.fileInfoIdx(sess.overlay.canonicalize(midFile))
let otherIdx = sess.conf.fileInfoIdx(sess.overlay.canonicalize(otherFile))
let leafIdx = sess.conf.fileInfoIdx(sess.overlay.canonicalize(leafFile))
let sysModPtr = sess.graph.systemModule

# 2. Leaf-only edit must evict ONLY leafFile (preserving base, mid, other, system)
sess.setOverlay(leafFile, """
import wmid, wother, std/tables
proc leafRun*(): int =
  var t = initTable[string, int]()
  t[otherTag()] = midVal()
  t[otherTag()] + 1
""")
let evLeaf = sess.syncAndInvalidate()
doAssert leafIdx in evLeaf
doAssert baseIdx notin evLeaf
doAssert midIdx notin evLeaf
doAssert otherIdx notin evLeaf
doAssert sess.graph.systemModule == sysModPtr
doAssert sess.graph.getModule(midIdx) != nil
doAssert sess.graph.getModule(otherIdx) != nil
let rWarm1 = sess.checkProject(leafFile)
doAssert rWarm1.ok
doAssert rWarm1.recompiledModules == 1, "expected 1 recompiled module, got " & $rWarm1.recompiledModules

# 3. Edit to `base.nim` must transitively evict base -> mid -> leaf, keeping other & system warm
sess.setOverlay(baseFile, """
proc baseVal*(): int = 20
""")
let evBase = sess.syncAndInvalidate()
doAssert baseIdx in evBase
doAssert midIdx in evBase
doAssert leafIdx in evBase
doAssert otherIdx notin evBase
doAssert sess.graph.systemModule == sysModPtr
doAssert sess.graph.getModule(otherIdx) != nil
doAssert sess.checkProject(leafFile).ok

# 4. Edit to included file `winc.nim` must evict mid -> leaf via inclToMod
sess.setOverlay(incFile, """
const IncOffset* = 99
""")
let evInc = sess.syncAndInvalidate()
doAssert midIdx in evInc
doAssert leafIdx in evInc
doAssert baseIdx notin evInc
doAssert otherIdx notin evInc
doAssert sess.checkProject(leafFile).ok

# 5. Edit to staticRead asset `wasset.txt` must evict mid -> leaf via conf.icFileReads
sess.setOverlay(assetFile, "asset-version-2-longer")
let evAsset = sess.syncAndInvalidate()
doAssert midIdx in evAsset
doAssert leafIdx in evAsset
doAssert otherIdx notin evAsset
doAssert sess.checkProject(leafFile).ok

# 6. 25 warm edit / invalidate / check / defAt cycles verifying speed & bounded ORC memory
var warmMemEarly = 0
var warmMemLate = 0
for iter in 10 .. 34:
  let leafSrc = """
import wmid, wother, std/tables
proc leafRun*(): int =
  var t = initTable[string, int]()
  t[otherTag()] = midVal()
  t[otherTag()] + """ & $iter & "\n"
  sess.setOverlay(leafFile, leafSrc)
  let ev = sess.syncAndInvalidate()
  doAssert leafIdx in ev and midIdx notin ev and baseIdx notin ev
  let r = sess.checkProject(leafFile)
  doAssert r.ok
  doAssert r.recompiledModules == 1
  let d = sess.defAt(leafFile, leafFile, 4, 18) # `midVal`
  doAssert d.isSome and d.get.name == "midVal"
  if iter == 14:
    GC_fullCollect()
    warmMemEarly = getOccupiedMem()
  elif iter == 34:
    GC_fullCollect()
    warmMemLate = getOccupiedMem()

doAssert sess.graph.systemModule == sysModPtr
# Bounded ORC memory check across 20 cycles after warmup (allow modest allocator slack, no runaway growth)
let memDelta = warmMemLate - warmMemEarly
doAssert memDelta < 16 * 1024 * 1024,
  "ORC occupied memory grew unexpectedly across 20 warm cycles: early=" &
  $warmMemEarly & " late=" & $warmMemLate & " delta=" & $memDelta

sess.close()

# 7. Repeated broken overlay check MUST NOT return false-green & warm warnings MUST persist
block repeatedBrokenOverlayAndWarmWarnings:
  let dir = getTempDir() / ("nimquery_overlay_cache_" & $getCurrentProcessId())
  if dirExists(dir): removeDir(dir)
  createDir(dir)
  defer:
    if dirExists(dir): removeDir(dir)

  let typesF = AbsoluteFile(dir / "mtypes.nim")
  let engF = AbsoluteFile(dir / "mengine.nim")
  let mainF = AbsoluteFile(dir / "mmain.nim")

  writeFile(typesF.string, """type
  Mode* = enum
    mA, mB
""")
  writeFile(engF.string, """import std/strutils
import ./mtypes

proc describe*(m: Mode): string =
  case m
  of mA: "a"
  of mB: "b"
""")
  writeFile(mainF.string, """import ./mtypes
import ./mengine
echo describe(mA)
""")

  let qs = newQuerySession(searchPaths = @[dir], stdlibPath = stdlib)
  defer: qs.close()
  qs.preloadStdlib(["system"])

  let c1 = qs.checkProject(mainF)
  doAssert c1.ok, "expected clean c1: " & $c1.errors
  doAssert c1.warnings.len >= 1, "expected UnusedImport warning on c1"

  let c2 = qs.checkProject(mainF)
  doAssert c2.ok
  doAssert c2.warnings.len >= 1, "expected UnusedImport warning to persist on c2"

  let brokenTypes = """type
  Mode* = enum
    mA, mB, mC
"""
  qs.setOverlay(typesF, brokenTypes)
  let b1 = qs.checkProject(mainF)
  doAssert not b1.ok and b1.errors.len > 0, "expected b1 error on non-exhaustive case"
  qs.clearAllOverlays()

  qs.setOverlay(typesF, brokenTypes)
  let b2 = qs.checkProject(mainF)
  doAssert not b2.ok and b2.errors.len > 0, "b2 MUST NOT return false-green on repeated broken overlay!"
  qs.clearAllOverlays()

  let c3 = qs.checkProject(mainF)
  doAssert c3.ok, "expected clean recovery c3: " & $c3.errors
  doAssert c3.warnings.len >= 1, "expected UnusedImport warning on c3"

# 8. Automatic project config.nims loading (--path & --define)
block projectConfigNimsLoading:
  let dir = getTempDir() / ("nimquery_cfg_nims_" & $getCurrentProcessId())
  if dirExists(dir): removeDir(dir)
  createDir(dir / "src")
  createDir(dir / "tests")
  defer:
    if dirExists(dir): removeDir(dir)

  writeFile(dir / "src" / "mylib.nim", """proc greet*(who: string): string = "hi " & who
""")
  writeFile(dir / "tests" / "config.nims", """switch("path", "../src")
switch("define", "fromConfigNims")
""")
  writeFile(dir / "tests" / "t_use.nim", """import mylib
when not defined(fromConfigNims):
  {.error: "config.nims was not loaded!".}
doAssert greet("nim") == "hi nim"
""")

  let qs = newQuerySession(searchPaths = @[], stdlibPath = stdlib)
  defer: qs.close()
  qs.preloadStdlib(["system"])
  let r = qs.checkProject(AbsoluteFile(dir / "tests" / "t_use.nim"))
  doAssert r.ok, "expected config.nims project check to pass, got: " & $r.errors

echo "nimquery warm passed"
