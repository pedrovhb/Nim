## Fresh-process controls for node-owned comment storage.
import compiler/ast
import std/[json, os, strutils]

when defined(commentLifetimeProbe):
  import compiler/[nimeval, llstream]

type Sample = object
  completed: int
  nativeOccupiedBytes: int

proc commentedNodes() =
  var nodes: seq[PNode]
  for index in 0..<128:
    let node = when defined(commentCycleProbe): newNode(nkStmtList)
               else: newIntNode(nkIntLit, index)
    when defined(commentCycleProbe): node.add node
    node.comment = repeat(char(ord('a') + index mod 26), 32_768) & $index
    nodes.add node
  doAssert nodes[^1].comment.endsWith("127")
  when defined(commentExplicitDrop):
    nodes.setLen(0)
    reset(nodes)

when defined(commentLifetimeProbe):
  proc interpreterLifetime() =
    let library = findNimStdLibCompileTime()
    let interpreter = createInterpreter(getTempDir() / "comment_lifetime.nim",
      [library, library / "pure", library / "core"])
    interpreter.evalScript(llStreamOpen(
      "var value* = newSeq[int](4096)\nproc count*(): int = value.len"))
    doAssert interpreter.callRoutine(interpreter.selectRoutine("count"), []).intVal == 4096
    destroyInterpreter(interpreter)

proc main() =
  let mode = if paramCount() > 0: paramStr(1) else: "nodes"
  doAssert mode in ["nodes", "lifetimes"]
  var samples: array[13, Sample]
  GC_fullCollect()
  samples[0] = Sample(completed: 0, nativeOccupiedBytes: getOccupiedMem())
  for index in 1..12:
    if mode == "nodes": commentedNodes()
    else:
      when defined(commentLifetimeProbe): interpreterLifetime()
      else: quit("build with -d:commentLifetimeProbe to run interpreter lifetimes")
    GC_fullCollect()
    samples[index] = Sample(completed: index, nativeOccupiedBytes: getOccupiedMem())
  echo %*{"experiment": mode, "ownedComments": defined(nimCompilerOwnedComments),
    "explicitDrop": defined(commentExplicitDrop),
    "cyclicNodes": defined(commentCycleProbe),
    "cycleTracking": defined(nimCompilerCycleTracking),
    "memoryManager": (when defined(gcArc): "arc" elif defined(gcOrc): "orc" else: "refc"),
    "nodeSizeBytes": sizeof(TNode), "samples": samples,
    "note": "fresh process, fixed-size sample array, GC_fullCollect after local references leave scope; native occupied bytes, not RSS"}

main()
