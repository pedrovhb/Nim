discard """
  output: "nimquery check passed"
  matrix: "--mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments"
"""

import std/[os, strutils, compilesettings]
import compiler/[nimquery, pathutils, lineinfos]

let stdlib = querySetting(libPath)
let virtDir = getTempDir() / "nimquery_virt_check_never_created"
doAssert not dirExists(virtDir)

let helperFile = AbsoluteFile(virtDir / "vhelper.nim")
let mainFile = AbsoluteFile(virtDir / "vmain.nim")
let fatalFile = AbsoluteFile(virtDir / "vfatal.nim")
let warnFile = AbsoluteFile(virtDir / "vwarn.nim")

let sess = newQuerySession(searchPaths = [virtDir], stdlibPath = stdlib)
sess.preloadStdlib(["system"])

# 1. Zero-disk virtual files canonicalize and check cleanly
let goodHelper = """
proc greet*(name: string): string =
  "hello " & name
"""
let goodMain = """
import vhelper
let msg = greet("world")
doAssert msg == "hello world"
"""
sess.setOverlay(helperFile, goodHelper)
sess.setOverlay(mainFile, goodMain)

let r1 = sess.checkProject(mainFile)
doAssert r1.ok, "expected clean virtual project, got errors: " & $r1.errors
doAssert r1.errors.len == 0
doAssert not fileExists(helperFile.string)
doAssert not fileExists(mainFile.string)

# 2. Type error in overlay produces structured diagnostic with exact ByteSpan
let badMain = """
import vhelper
let n: int = greet("world")
"""
sess.setOverlay(mainFile, badMain)
let r2 = sess.checkProject(mainFile)
doAssert not r2.ok
doAssert r2.errors.len >= 1
doAssert r2.errors[0].line == 2
doAssert r2.errors[0].startByte >= 0
doAssert r2.errors[0].endByte >= r2.errors[0].startByte
doAssert "type mismatch" in r2.errors[0].msg

# Restore goodMain
sess.setOverlay(mainFile, goodMain)
let r2b = sess.checkProject(mainFile)
doAssert r2b.ok

# 3. warningAsError promotion
let warnSrc = """
import std/strutils
let x = 1
echo x
"""
sess.setOverlay(warnFile, warnSrc)
let rw1 = sess.checkFile(warnFile)
doAssert rw1.ok, "warning alone should not fail check, got errors: " & $rw1.errors
var sawUnusedImportWarn = false
for w in rw1.warnings:
  if w.msgKind == warnUnusedImportX:
    sawUnusedImportWarn = true
    doAssert w.hintCode == "UnusedImport"
    doAssert not w.isWarningAsError
doAssert sawUnusedImportWarn, "expected UnusedImport warning, got: " & $rw1.diagnostics

sess.conf.warningAsErrors.incl(warnUnusedImportX)
let rw2 = sess.checkFile(warnFile)
doAssert not rw2.ok, "warningAsError should fail check"
var sawPromoted = false
for e in rw2.errors:
  if e.msgKind == warnUnusedImportX and e.isWarningAsError:
    sawPromoted = true
    doAssert e.severity == qsError
doAssert sawPromoted, "expected promoted warningAsError error"
sess.conf.warningAsErrors.excl(warnUnusedImportX)

# 4. {.fatal.} must NOT terminate host or leak to stdout/stderr
let fatalSrc = """
{.fatal: "intentional embedded fatal".}
let x = 1
"""
sess.setOverlay(fatalFile, fatalSrc)
let rf = sess.checkFile(fatalFile)
doAssert not rf.ok
var sawFatal = false
for e in rf.errors:
  if "intentional embedded fatal" in e.msg:
    sawFatal = true
doAssert sawFatal, "expected captured fatal diagnostic, got: " & $rf.errors

# 5. Speculative withTempOverlay rollback
sess.withTempOverlay(helperFile, "proc greet*(name: int): int = name\n"):
  let rSpec = sess.checkProject(mainFile)
  doAssert not rSpec.ok, "speculative incompatible edit should fail check"

let rAfter = sess.checkProject(mainFile)
doAssert rAfter.ok, "after withTempOverlay rollback, project must pass again"
doAssert not dirExists(virtDir), "must never create files on disk"

sess.close()
echo "nimquery check passed"
