discard """
  output: "compiler source provider passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import ../../compiler/[lineinfos, msgs, nimeval, options, pathutils, vm, vmdef]
import ../../dist/checksums/src/checksums/sha1
import std/[algorithm, importutils, os, strtabs, strutils, tables]

privateAccess(Interpreter)

type MemorySources = ref object
  files: Table[string, string]
  reads: seq[string]

proc key(path: string): string =
  normalizedPath(path)

proc providerFor(memory: MemorySources): SourceProvider =
  result = SourceProvider(
    exists: proc(path: AbsoluteFile): bool {.gcsafe.} =
      memory.files.hasKey(key(path.string)),
    read: proc(path: AbsoluteFile): string {.gcsafe.} =
      let name = key(path.string)
      if not memory.files.hasKey(name):
        raise newException(IOError, "missing virtual source: " & name)
      memory.reads.add name
      memory.files[name],
    canonicalize: proc(path: AbsoluteFile): AbsoluteFile {.gcsafe.} =
      doAssert not path.isEmpty, "empty path reached provider canonicalize"
      AbsoluteFile(key(path.string)),
    listFiles: proc(directory: AbsoluteDir): seq[AbsoluteFile] {.gcsafe.} =
      var names: seq[string]
      for name in memory.files.keys:
        if parentDir(name) == key(directory.string):
          names.add name
      names.sort()
      for name in names:
        result.add AbsoluteFile(name))

let nativeLibrary = findNimStdLibCompileTime()
# This root is an identity namespace, never a directory created by the test.
let root = getTempDir() / "nim_compilerapi_virtual_sources"
doAssert not dirExists(root)
let library = root / "lib"
let app = root / "app"
let main = app / "main.nim"
let helper = app / "sub" / "helper.nim"
let leaf = app / "sub" / "leaf.nim"
let piece = app / "sub" / "piece.nim"
let payload = app / "sub" / "payload.txt"
let dirty = app / "leaf.editor.nim"

let memory = MemorySources(files: initTable[string, string]())
# Snapshot the matching standard library before constructing any interpreter.
# Provider callbacks below perform no filesystem access or fallback.
for path in walkDirRec(nativeLibrary):
  if path.endsWith(".nim"):
    memory.files[key(library / relativePath(path, nativeLibrary))] = readFile(path)
memory.files[key(app / "demo.nimble")] = "# package identity only\n"
memory.files[key(main)] = """
import std/strutils
import ./sub/helper
let answer* = decorated() & ":" & "ab".toUpperAscii
"""
memory.files[key(helper)] = """
import ./leaf
include ./piece
proc decorated*(): string = $(base + increment) & staticRead("payload.txt")
"""
memory.files[key(leaf)] = "const base* = 40\n"
memory.files[key(piece)] = "const increment = 2\n"
memory.files[key(payload)] = "!"
memory.files[key(dirty)] = "const base* = 80\n"

memory.files[key(library / "missing.nim")] = "discard\n"

let lineCases = [
  ("empty", "", newSeq[string]()),
  ("plain", "first", @["first"]),
  ("lf", "first\n", @["first"]),
  ("crlf", "first\r\nsecond\r\n", @["first", "second"]),
  ("blank", "\n", @[""]),
  ("trailing", "first\n\n", @["first", ""]),
  ("cr", "first\rsecond", @["first", "second"])]
for item in lineCases:
  memory.files[key(app / (item[0] & ".txt"))] = item[1]

let provider = providerFor(memory)
let paths = [library, library / "pure", library / "core"]

proc openInterpreter(): Interpreter =
  createInterpreter(main, paths, sourceProvider = provider)

proc answer(interpreter: Interpreter): string =
  interpreter.evalScript()
  let symbol = interpreter.selectUniqueSymbol("answer")
  doAssert symbol != nil
  interpreter.getGlobalValue(symbol).strVal

let first = openInterpreter()
let conf = first.graph.config
doAssert answer(first) == "42!:AB"
for item in lineCases:
  let index = fileInfoIdx(conf, AbsoluteFile(app / (item[0] & ".txt")))
  doAssert conf.numLines(index) == item[2].len
  for line, expected in item[2]:
    doAssert conf.sourceLine(newLineInfo(index, line + 1, 0)) == expected
  doAssert conf.sourceLine(newLineInfo(index, 0, 0)) == ""
  doAssert conf.sourceLine(newLineInfo(index, item[2].len + 1, 0)) == ""

for name in [main, helper, leaf, piece, payload, library / "system.nim"]:
  doAssert key(name) in memory.reads
doAssert getPackageName(conf, main) == "demo"
let canonical = fileInfoIdx(conf, AbsoluteFile(helper))
doAssert fileInfoIdx(conf, AbsoluteFile(app / "sub" / ".." / "sub" /
  "helper.nim")) == canonical
doAssert conf.sourceLine(newLineInfo(fileInfoIdx(conf, AbsoluteFile(leaf)),
  1, 0)) == "const base* = 40"
# A provider miss must remain a miss even when an actual host file exists.
let hostFile = AbsoluteFile(nativeLibrary / "system.nim")
doAssert fileExists(hostFile.string)
doAssert not conf.sourceExists(hostFile)
doAssert findFile(conf, hostFile.string).isEmpty
doAssert conf.openSource(hostFile) == nil
var missingRejected = false
try:
  discard conf.readSource(hostFile)
except IOError, OSError:
  missingRejected = true
doAssert missingRejected
doAssert not conf.sourceExists(AbsoluteFile(""))
doAssert conf.openSource(AbsoluteFile("")) == nil
var emptyRejected = false
try:
  discard conf.readSource(AbsoluteFile(""))
except IOError:
  emptyRejected = true
doAssert emptyRejected
# Explicit relative imports must not fall back to unrelated search paths.
doAssert findModule(conf, "./missing", main).isEmpty
first.destroyInterpreter()

# Changes are observed by a fresh graph; this is not hot-reload invalidation.
memory.files[key(leaf)] = "const base* = 60\n"
let second = openInterpreter()
doAssert answer(second) == "62!:AB"
second.destroyInterpreter()

# Existing dirty-file selection feeds both parsing and diagnostic snippets.
let third = openInterpreter()
let dirtyConf = third.graph.config
let leafIndex = fileInfoIdx(dirtyConf, AbsoluteFile(leaf))
dirtyConf.setDirtyFile(leafIndex, AbsoluteFile(dirty))
doAssert answer(third) == "82!:AB"
doAssert dirtyConf.sourceLine(newLineInfo(leafIndex, 1, 0)) ==
  "const base* = 80"
doAssert key(dirty) in memory.reads
doAssert third.graph.cachedFiles[key(leaf)] ==
  $secureHash(memory.files[key(dirty)])
when defined(nimsuggest):
  doAssert msgs.getHash(dirtyConf, leafIndex) ==
    $secureHash(memory.files[key(dirty)])
third.destroyInterpreter()

# Optional listing has no implicit native-directory fallback.
let noListing = providerFor(memory)
noListing.listFiles = nil
let bareConf = newConfigRef()
bareConf.sourceProvider = noListing
doAssert getNimbleFile(bareConf, main) == ""
let nativeConf = newConfigRef()
let nativePackage = getNimbleFile(nativeConf, currentSourcePath())
doAssert nativePackage.len > 0
doAssert getNimbleFile(bareConf, currentSourcePath()) == ""
# getPrefixDir under SourceProvider derives from libpath without host getAppDir()
block prefixDirVirtual:
  let spConf = newConfigRef()
  spConf.sourceProvider = noListing
  spConf.libpath = AbsoluteDir(library & "/")
  doAssert getPrefixDir(spConf) == AbsoluteDir(root)
  doAssert spConf.prefixDir == AbsoluteDir(root)
  doAssert pathSubs(spConf, "$nim/doc", "") == normalizedPath(root / "doc")

  let emptyLibConf = newConfigRef()
  emptyLibConf.sourceProvider = noListing
  doAssert getPrefixDir(emptyLibConf) == AbsoluteDir("/")
  doAssert emptyLibConf.prefixDir == AbsoluteDir("/")

# First-class SourceProvider.packageName without any .nimble files
block virtualPackageName:
  let vpRoot = getTempDir() / "nim_compilerapi_vpkg_only"
  doAssert not dirExists(vpRoot)
  let vpLib = vpRoot / "lib"
  let vpApp = vpRoot / "app"
  let vpMain = vpApp / "main.nim"
  let vpMod = vpApp / "my_mod.nim"

  var vpFiles = initTable[string, string]()
  for path in walkDirRec(nativeLibrary):
    if path.endsWith(".nim"):
      vpFiles[key(vpLib / relativePath(path, nativeLibrary))] = readFile(path)
  vpFiles[key(vpMod)] = """
proc hostGreet*(name: string): string =
  discard
"""
  vpFiles[key(vpMain)] = """
import ./my_mod
let greeting* = hostGreet("world")
"""

  var pkgCalls = 0
  let vpProvider = SourceProvider(
    exists: proc(path: AbsoluteFile): bool {.gcsafe.} =
      {.cast(gcsafe).}: vpFiles.hasKey(key(path.string)),
    read: proc(path: AbsoluteFile): string {.gcsafe.} =
      {.cast(gcsafe).}:
        let k = key(path.string)
        if not vpFiles.hasKey(k):
          raise newException(IOError, "missing virtual source: " & k)
        vpFiles[k],
    canonicalize: proc(path: AbsoluteFile): AbsoluteFile {.gcsafe.} =
      doAssert not path.isEmpty
      AbsoluteFile(key(path.string)),
    packageName: proc(path: AbsoluteFile): string {.gcsafe.} =
      {.cast(gcsafe).}:
        inc pkgCalls
        let p = key(path.string)
        if p.startsWith(key(vpApp)):
          return "virtual"
        return ""
  )

  # Verify caching & fallback directly on ConfigRef (ZERO .nimble files)
  let vpConf = newConfigRef()
  vpConf.sourceProvider = vpProvider
  doAssert getNimbleFile(vpConf, vpMod) == ""
  doAssert getPackageName(vpConf, vpMod) == "virtual"
  let callsAfterFirst = pkgCalls
  doAssert getPackageName(vpConf, vpMod) == "virtual"
  doAssert pkgCalls == callsAfterFirst, "expected packageName result to be cached"
  doAssert getPackageName(vpConf, vpLib / "system.nim") == "unknown"

  # Verify implementRoutine("virtual", "my_mod", ...) works with ZERO .nimble files
  let vpInterp = createInterpreter(
    vpMain,
    [vpLib, vpLib / "pure", vpLib / "core"],
    sourceProvider = vpProvider
  )
  defer: vpInterp.destroyInterpreter()
  vpInterp.implementRoutine("virtual", "my_mod", "hostGreet", proc(a: VmArgs) {.gcsafe.} =
    {.cast(gcsafe).}:
      let who = getString(a, 0)
      setResult(a, "hello " & who)
  )
  vpInterp.evalScript()
  let sym = vpInterp.selectUniqueSymbol("greeting")
  doAssert sym != nil
  doAssert vpInterp.getGlobalValue(sym).strVal == "hello world"

echo "compiler source provider passed"
