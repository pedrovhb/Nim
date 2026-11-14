discard """
  output: "Compiler node-owned comments passed"
  joinable: false
  matrix: "--mm:orc -d:nimCompilerOwnedComments; --mm:refc -d:nimCompilerOwnedComments; --mm:orc -d:nimCompilerOwnedComments -d:nimCompilerCycleTracking"
"""

import ../../compiler/[ast, nimeval, llstream]
import std/[os, strutils]

proc copyAndTransitionControls() =
  let original = newIntNode(nkIntLit, 42)
  original.comment = "integer documentation"
  let copied = copyNode(original)
  doAssert copied.comment == original.comment
  copied.comment = "independent copy"
  doAssert original.comment == "integer documentation"
  original.transitionIntKind(nkInt64Lit)
  doAssert original.comment == "integer documentation"
  original.transitionIntToFloatKind(nkFloatLit)
  doAssert original.floatVal == 42.0
  doAssert original.comment == "integer documentation"

  let tree = newTree(nkStmtList, original, copied)
  tree.comment = "parent documentation"
  let deep = copyTree(tree)
  let shallow = shallowCopy(tree)
  let filtered = copyTreeWithoutNode(tree, copied)
  doAssert deep.comment == tree.comment
  doAssert deep[0].comment == original.comment
  doAssert deep[1].comment == copied.comment
  doAssert shallow.comment == tree.comment
  doAssert shallow.len == 2
  doAssert filtered.comment == tree.comment
  doAssert filtered.len == 1
  doAssert filtered[0].comment == original.comment
  tree.transitionSonsKind(nkTupleConstr)
  doAssert tree.comment == "parent documentation"
  doAssert tree[0] == original

  let symbolic = newNode(nkEmpty)
  symbolic.comment = "transition documentation"
  symbolic.transitionNoneToSym()
  doAssert symbolic.comment == "transition documentation"
  doAssert symbolic.kind == nkSym

  # The NIF serializer uses these hooks rather than reading a storage field.
  nodeCommentWriter(symbolic, "serializer hook documentation")
  doAssert nodeCommentReader(symbolic) == "serializer hook documentation"
  symbolic.comment = ""
  doAssert symbolic.comment == ""
  doAssert nfHasComment notin symbolic.flags

  when defined(nimCompilerOwnedComments):
    symbolic.comment = "owned string with a separately cleared presence flag"
    symbolic.flags.excl nfHasComment
    symbolic.comment = ""
    doAssert symbolic.commentField == nil

    let wholeCopy = newNode(nkSym)
    symbolic.comment = "shared box with value semantics"
    wholeCopy[] = symbolic[]
    symbolic.comment = symbolic.comment
    doAssert wholeCopy.comment == "shared box with value semantics"
    symbolic.comment = "replacement box"
    doAssert wholeCopy.comment == "shared box with value semantics"
    wholeCopy.comment = ""
    doAssert symbolic.comment == "replacement box"

  reset(original[])
  doAssert original.comment == ""
  doAssert nfHasComment notin original.flags
  doAssert deep[0].comment == "integer documentation"
  GC_fullCollect()
  doAssert tree.comment == "parent documentation"
  doAssert deep[1].comment == "independent copy"

proc findComment(node: PNode; text: string): PNode =
  if node == nil: return
  if node.comment == text: return node
  for index in 0..<node.safeLen:
    result = findComment(node[index], text)
    if result != nil: return

proc interpreterControls() =
  let library = findNimStdLibCompileTime()
  let paths = [library, library / "pure", library / "core"]
  let first = createInterpreter(getTempDir() / "comment_first.nim", paths)
  let second = createInterpreter(getTempDir() / "comment_second.nim", paths)
  first.evalScript(llStreamOpen(
    "proc answer*(): int =\n  ## first interpreter documentation\n  17"))
  second.evalScript(llStreamOpen(
    "proc answer*(): int =\n  ## second interpreter documentation\n  29"))
  let firstSymbol = first.selectRoutine("answer")
  let secondSymbol = second.selectRoutine("answer")
  let retainedFirst = findComment(firstSymbol.ast, "first interpreter documentation")
  let retainedSecond = findComment(secondSymbol.ast, "second interpreter documentation")
  doAssert retainedFirst != nil and retainedSecond != nil
  destroyInterpreter(first)
  GC_fullCollect()
  doAssert retainedFirst.comment == "first interpreter documentation"
  doAssert retainedSecond.comment == "second interpreter documentation"
  doAssert second.callRoutine(secondSymbol, []).intVal == 29
  destroyInterpreter(second)
  GC_fullCollect()
  doAssert retainedFirst.comment == "first interpreter documentation"
  doAssert retainedSecond.comment == "second interpreter documentation"

proc allocateCommentedNodes() =
  var nodes: seq[PNode]
  for index in 0..<128:
    let node = newIntNode(nkIntLit, index)
    node.comment = repeat(char(ord('a') + index mod 26), 32_768) & $index
    nodes.add node
  doAssert nodes.len == 128
  doAssert nodes[^1].comment.endsWith("127")
  # Release native roots explicitly so refc's conservative stack scan cannot
  # keep the last sequence alive after this procedure returns.
  nodes.setLen(0)
  reset(nodes)

proc allocationControl() =
  GC_fullCollect()
  let before = getOccupiedMem()
  allocateCommentedNodes()
  GC_fullCollect()
  # The side table retains over four MiB even after every source node dies.
  # refc may conservatively keep a few individual strings in machine registers.
  const allowance = when defined(gcRefc): 128 * 1024 else: 64 * 1024
  let after = getOccupiedMem()
  doAssert after <= before + allowance, "native comment bytes before=" & $before & " after=" & $after

copyAndTransitionControls()
interpreterControls()
allocationControl()
echo "Compiler node-owned comments passed"
