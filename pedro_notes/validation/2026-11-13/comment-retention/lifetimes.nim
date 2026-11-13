import compiler/[nimeval, llstream, ast]
import std/[json, os, strutils]

proc rssKiB(): int =
  when defined(linux):
    for line in readFile("/proc/self/status").splitLines:
      if line.startsWith("VmRSS:"):
        return parseInt(line.splitWhitespace[1])

proc oneLifetime() =
  let library = findNimStdLibCompileTime()
  let interpreter = createInterpreter(getCurrentDir() / "comment_probe.nim",
    [library, library / "pure", library / "core"])
  interpreter.evalScript(llStreamOpen(
    "var value* = newSeq[int](4096)\nproc count*(): int = value.len"))
  doAssert interpreter.callRoutine(interpreter.selectRoutine("count"), []).intVal == 4096
  destroyInterpreter(interpreter)

proc retainedNodeControl() =
  let node = newNode(nkCommentStmt)
  node.comment = "comment on a still-live caller-owned node"
  let before = node.comment
  discardAllCommentsForRetentionProbe()
  let after = node.comment
  doAssert before.len > 0 and after.len == 0
  echo %*{"experiment": "retained-node-comment", "before": before,
    "after": after,
    "meaning": "global clearing also removes comments belonging to live nodes"}

let mode = if paramCount() > 0: paramStr(1) else: "retain"
if mode == "retained-node":
  retainedNodeControl()
  quit(0)
doAssert mode in ["retain", "reset"]

var samples = newJArray()
let initial = commentRetentionProbeStats()
samples.add %*{"sessions": 0, "rssKiB": rssKiB(),
  "nativeOccupiedBytes": getOccupiedMem(), "commentEntries": initial.entries,
  "commentBytes": initial.bytes}
for index in 1..12:
  oneLifetime()
  let beforeReset = commentRetentionProbeStats()
  if mode == "reset":
    discardAllCommentsForRetentionProbe()
  GC_fullCollect()
  let afterReset = commentRetentionProbeStats()
  samples.add %*{"sessions": index, "rssKiB": rssKiB(),
    "nativeOccupiedBytes": getOccupiedMem(),
    "commentEntriesBeforeReset": beforeReset.entries,
    "commentBytesBeforeReset": beforeReset.bytes,
    "commentEntries": afterReset.entries, "commentBytes": afterReset.bytes}

echo %*{"experiment": "comment-retention-lifetimes", "mode": mode,
  "samples": samples,
  "note": "fresh process; create/eval/call/destroy; optional probe-only global comment reset; local references dropped and GC_fullCollect after every lifetime"}
