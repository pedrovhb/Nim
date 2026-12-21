#
#
#           The Nim Compiler
#        (c) Copyright 2020 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Optimizer:
## - elide 'wasMoved(x); destroy(x)' pairs
## - recognize "all paths lead to 'wasMoved(x)'"

import
  ast, renderer, idents, types, lineinfos

from magicsys import sysTypeFromName
from modulegraphs import ModuleGraph
from trees import exprStructuralEquivalent, getMagic, getRoot

import std/[strutils, intsets]

# The optional pair optimization below cannot decide whether an unavailable
# destructor is needed. In particular a call can raise *after* taking a sink
# argument, and removing the reset itself isn't always legal. Check the
# lowered scope, before optimization, only for locations with an error hook.
type
  LeakKind* = enum
    lkNone, lkFallthrough, lkReturn, lkBreak, lkRaise, lkUnknownRaise
  LeakWitness* = object
    kind*: LeakKind
    info*: TLineInfo
    exception*: PType
    callee*: PNode
  State = enum
    unreachable, empty, live, escaped # join with max: one live path needs cleanup
  Slot = object
    sym, wasMoved: PSym
    probe: PNode
    probeState: ptr State
    probeAfterRhs: bool
  Exit = object
    kind: TNodeKind # return, raise, or break
    label: PSym
    exception: PType # nil for an unknown exception
    info: TLineInfo
    callee: PNode
    state: State

proc isDefectType(t, defectType: PType): bool =
  if t == nil or defectType == nil: return false
  let a = t.skipTypes(skipPtrs)
  let b = defectType.skipTypes(skipPtrs)
  a.kind == tyObject and b.kind == tyObject and safeInheritanceDiff(a, b) <= 0

proc defectBase*(g: ModuleGraph; info: TLineInfo): PType =
  sysTypeFromName(g, info, "Defect")

proc addExit(exits: var seq[Exit]; path: Exit) =
  if path.state == unreachable: return
  for e in exits.mitems:
    if e.kind == path.kind and e.label == path.label and e.exception == path.exception:
      if path.state > e.state:
        e.state = path.state
        e.info = path.info
        e.callee = path.callee
      return
  exits.add path

proc addRaises(exits: var seq[Exit]; fn: PNode; info: TLineInfo; state: State) =
  # Linear discharge is modulo Defects, matching Nim's `raises` effect system.
  # Only catchable / declared / unknown exception exits are tracked.
  if fn.kind == nkSym and fn.sym.magic == mNone:
    if fn.sym.kind == skMethod:
      if canRaise(fn):
        exits.addExit Exit(kind: nkRaiseStmt, state: state, info: info, callee: fn)
      return
    if {sfNeverRaises, sfCompilerProc, sfImportc} * fn.sym.flags != {}: return
  if canRaise(fn):
    if fn.typ != nil:
      let t = fn.typ.skipTypes(abstractInst)
      if t.kind == tyProc and t.n != nil:
        let effects = effectsOf(t)
        if effects.len >= effectListLen and effects[exceptionEffects] != nil and
            effects[exceptionEffects].len > 0:
          for exc in effects[exceptionEffects]:
            exits.addExit Exit(kind: nkRaiseStmt, state: state,
                               exception: exc.typ, info: info, callee: fn)
          return
    exits.addExit Exit(kind: nkRaiseStmt, state: state, info: info, callee: fn)

proc handlerInput(paths: var seq[Exit]; branch: PNode): State =
  # An exception known only by a base class may take a more specific
  # handler or propagate further. Remove only fully caught paths.
  result = unreachable
  for i in countdown(paths.high, 0):
    let path = paths[i]
    if path.kind != nkRaiseStmt: continue
    var caught = branch.len == 1
    var possible = path.exception == nil
    for j in 0..<branch.len-1:
      let t = if branch[j].isInfixAs: branch[j][1].typ else: branch[j].typ
      if path.exception != nil and t != nil and
          path.exception.skipTypes(skipPtrs).kind == tyObject and t.skipTypes(skipPtrs).kind == tyObject:
        let diff = safeInheritanceDiff(path.exception, t)
        if diff <= 0: caught = true
        if diff != high(int): possible = true
      else:
        possible = true
    if caught or possible: result = max(result, path.state)
    if caught: paths.del i

proc owns(t, part: PType; seen: var IntSet): bool =
  ## Whether a value of type `t` stores a `part` by value, so that an
  ## argument of type `t` can carry a moved `part` to a sink parameter.
  let t = t.skipTypes({tyGenericInst, tyAlias, tySink, tyDistinct})
  if sameType(t, part): return true
  case t.kind
  of tyTuple, tyArray, tySequence:
    for elem in t.kids:
      if owns(elem, part, seen): return true
    result = false
  of tyObject:
    if seen.containsOrIncl(t.id): return false
    proc fields(n: PNode; part: PType; seen: var IntSet): bool =
      if n.kind == nkSym: return owns(n.sym.typ, part, seen)
      result = false
      for child in n:
        if fields(child, part, seen): return true
    result = (t.baseClass != nil and owns(t.baseClass, part, seen)) or
      (t.n != nil and fields(t.n, part, seen))
  else:
    result = false

proc isFalse(n: PNode): bool =
  n.kind == nkSym and n.sym.kind == skEnumField and n.sym.position == 0 or
    n.kind == nkIntLit and n.intVal == 0

proc track(slot: Slot; n: PNode; input: State; exits: var seq[Exit]): State =
  ## Return the state on fallthrough. Keep exits separate so that a later
  ## move can't discharge a path which already left the scope.
  if input == unreachable: return unreachable
  if n == slot.probe:
    let state = if slot.probeAfterRhs: slot.track(n[^1], input, exits)
                else: input
    slot.probeState[] = max(slot.probeState[], state)
    # The generated sink becomes a first write. Record its precondition
    # above, but carry the new value around any loop back edge. A separate
    # pre-overwrite destructor already has an assignment following it.
    if slot.probeAfterRhs and state != unreachable: return max(state, live)
    return state
  result = input
  template step(child: PNode) =
    result = slot.track(child, result, exits)

  case n.kind
  of nkSym, nodesToIgnoreSet:
    discard
  of nkCallKinds:
    let magic = n.getMagic
    if magic in {mAnd, mOr}:
      step(n[1])
      if (magic == mAnd and isTrue(n[1])) or (magic == mOr and isFalse(n[1])):
        step(n[2])
      elif not isTrue(n[1]) and not isFalse(n[1]):
        result = max(result, slot.track(n[2], result, exits))
    elif n.len == 2 and n[0].kind == nkSym and
        (magic in {mWasMoved, mMove} or n[0].sym == slot.wasMoved) and
        n[1].skipHiddenAddr.kind == nkSym and n[1].skipHiddenAddr.sym == slot.sym:
      exits.addRaises(n[0], n.info, result)
      if result != escaped: result = empty
    else:
      let t = if n[0].typ != nil: n[0].typ.skipTypes(abstractInst) else: nil
      let params = if t != nil and t.kind == tyProc: t.signatureLen else: 0
      var pendingSink = false
      var writes = false
      for i in 0..<n.len:
        let before = result
        if pendingSink:
          # Until all arguments have been evaluated the callee hasn't
          # taken ownership of the already moved argument.
          var jumps: seq[Exit] = @[]
          result = slot.track(n[i], result, jumps)
          for e in jumps.mitems:
            e.state = max(e.state, live)
            exits.addExit e
        else:
          step(n[i])
        if i > 0 and i < params:
          if before == live and result == empty and isSinkTypeForParam(t[i]):
            # A constructor or a nested call can wrap the moved value.
            var seen = initIntSet()
            if owns(t[i], slot.sym.typ.skipTypes({tySink}), seen):
              pendingSink = true
          # Mutating magics such as `inc` don't wrap var arguments in
          # nkHiddenAddr. Check the formal after evaluating all arguments.
          if t[i].kind == tyVar and getRoot(n[i]) == slot.sym:
            writes = true
      if writes and result != unreachable: result = max(result, live)
      exits.addRaises(n[0], n.info, result)
  of nkAsgn, nkFastAsgn, nkSinkAsgn:
    # Evaluating the address precedes the RHS. Only a completed store gives
    # the destination a new value.
    step(n[0])
    step(n[1])
    if result != unreachable and getRoot(n[0]) == slot.sym:
      result = max(result, live)
  of nkAddr, nkHiddenAddr:
    step(n[0])
    # An explicitly saved address can still write after a subsequent move.
    if result != unreachable and getRoot(n[0]) == slot.sym:
      result = if n.kind == nkAddr: escaped else: max(result, live)
  of nkIfStmt, nkIfExpr:
    var joined = unreachable
    for branch in n:
      if branch.len == 2:
        step(branch[0])
        if isFalse(branch[0]): continue
        if isTrue(branch[0]):
          step(branch[1])
          break
        joined = max(joined, slot.track(branch[1], result, exits))
      else:
        step(branch[0])
    result = max(joined, result)
  of nkCaseStmt:
    step(n[0])
    let selector = n[0].typ.skipTypes(abstractVarRange - {tyTypeDesc}).kind
    let exhaustive = n[^1].kind == nkElse or selector notin {tyFloat..tyFloat128, tyString, tyCstring}
    var joined = if exhaustive: unreachable else: result
    var labels = 0
    for i in 1..<n.len:
      # transformCase appends `else: nil` even for `of true` + `of false`.
      if selector == tyBool and labels == 2: break
      if selector == tyBool:
        for j in 0..<n[i].len-1:
          let label = n[i][j]
          inc labels, if label.kind == nkRange and isFalse(label[0]) and isTrue(label[1]): 2 else: 1
      joined = max(joined, slot.track(n[i].lastSon, result, exits))
    result = joined
  of nkBlockStmt, nkBlockExpr, nkWhileStmt:
    var jumps: seq[Exit] = @[]
    if n.kind == nkWhileStmt:
      if isFalse(n[0]): return input
      var head = input
      while true:
        let cond = slot.track(n[0], head, jumps)
        let back = slot.track(n[1], cond, jumps)
        if back <= head:
          result = if isTrue(n[0]): unreachable else: cond
          break
        head = back
    else:
      result = slot.track(n[1], input, jumps)
    for e in jumps:
      if e.kind == nkBreakStmt and (e.label == nil or
          (n.kind != nkWhileStmt and n[0].kind == nkSym and e.label == n[0].sym)):
        result = max(result, e.state)
      else:
        exits.addExit e
  of nkBreakStmt:
    exits.addExit Exit(kind: n.kind, state: result,
                       label: if n[0].kind == nkSym: n[0].sym else: nil,
                       info: n.info)
    result = unreachable
  of nkReturnStmt, nkRaiseStmt:
    step(n[0])
    exits.addExit Exit(kind: n.kind, state: result,
                       exception: if n.kind == nkRaiseStmt: n[0].typ else: nil,
                       info: n.info)
    result = unreachable
  of nkTryStmt, nkHiddenTryStmt:
    var jumps, pending: seq[Exit] = @[]
    result = slot.track(n[0], input, jumps)
    for i in 1..<n.len:
      if n[i].kind == nkExceptBranch:
        let caught = jumps.handlerInput(n[i])
        result = max(result, slot.track(n[i].lastSon, caught, pending))
    for e in jumps: pending.addExit e
    if n[^1].kind == nkFinally:
      let fin = n[^1][0]
      step(fin)
      for e in pending.mitems:
        e.state = slot.track(fin, e.state, exits)
    for e in pending: exits.addExit e
  of nkWhenStmt:
    step(n[1][0]) # same `when nimvm` branch as destructor injection
  of nkPragmaBlock:
    step(n.lastSon)
  of nkObjConstr:
    # The type can be an unresolved generic application such as `Option[T]`,
    # which has the shape of a call without a callee to consult.
    for i in 1..<n.len: step(n[i])
  else:
    for child in n: step(child)

proc findLeak*(body: PNode; sym, wasMoved: PSym; defectType: PType): LeakWitness =
  var exits: seq[Exit] = @[]
  let slot = Slot(sym: sym, wasMoved: wasMoved)
  let start = if sym.kind == skParam or sfNoInit in sym.flags: live else: empty
  if slot.track(body, start, exits) >= live:
    return LeakWitness(kind: lkFallthrough)
  for e in exits:
    if e.state >= live:
      if e.kind == nkRaiseStmt and isDefectType(e.exception, defectType):
        continue
      case e.kind
      of nkReturnStmt:
        return LeakWitness(kind: lkReturn, info: e.info)
      of nkBreakStmt:
        return LeakWitness(kind: lkBreak, info: e.info)
      of nkRaiseStmt:
        if e.exception != nil:
          return LeakWitness(kind: lkRaise, info: e.info,
                             exception: e.exception, callee: e.callee)
        else:
          return LeakWitness(kind: lkUnknownRaise, info: e.info, callee: e.callee)
      else:
        return LeakWitness(kind: lkFallthrough, info: e.info)
  result = LeakWitness(kind: lkNone)

proc needsDestroy*(body: PNode; sym, wasMoved: PSym; defectType: PType): bool =
  findLeak(body, sym, wasMoved, defectType).kind != lkNone

proc emptyBefore*(body: PNode; sym, wasMoved: PSym;
                  probe: PNode; afterRhs = false): bool =
  var state = unreachable
  var exits: seq[Exit] = @[]
  let slot = Slot(sym: sym, wasMoved: wasMoved,
                  probe: probe, probeState: addr state,
                  probeAfterRhs: afterRhs)
  let start = if sym.kind == skParam or sfNoInit in sym.flags: live else: empty
  discard slot.track(body, start, exits)
  result = state == empty

const
  nfMarkForDeletion = nfNone # faster than a lookup table

type
  BasicBlock = object
    wasMovedLocs: seq[PNode]
    kind: TNodeKind
    hasReturn, hasBreak: bool
    label: PSym # can be nil
    parent: ptr BasicBlock
    symToDel: seq[PNode]

  Con = object
    somethingTodo: bool
    inFinally: int

proc invalidateWasMoved(c: var BasicBlock; x: PNode)

proc nestedBlock(parent: var BasicBlock; kind: TNodeKind): BasicBlock =
  BasicBlock(wasMovedLocs: @[], kind: kind, hasReturn: false, hasBreak: false,
    label: nil, parent: addr(parent))

proc breakStmt(b: var BasicBlock; n: PNode) =
  var it = addr(b)
  while it != nil:
    it.wasMovedLocs.setLen 0
    it.hasBreak = true

    if n.kind == nkSym:
      if it.label == n.sym: break
    else:
      # unnamed break leaves the block is nkWhileStmt or the like:
      if it.kind in {nkWhileStmt, nkBlockStmt, nkBlockExpr}: break

    it = it.parent

proc returnStmt(b: var BasicBlock) =
  b.hasReturn = true
  var it = addr(b)
  while it != nil:
    it.wasMovedLocs.setLen 0
    it = it.parent

proc mergeBasicBlockInfo(parent: var BasicBlock; this: BasicBlock) {.inline.} =
  if this.hasReturn:
    parent.wasMovedLocs.setLen 0
    parent.hasReturn = true
  elif this.symToDel.len > 0:
    parent.symToDel.add this.symToDel
    for i in this.symToDel:
      invalidateWasMoved(parent, i)

proc wasMovedTarget(matches: var IntSet; branch: seq[PNode]; moveTarget: PNode): bool =
  result = false
  for i in 0..<branch.len:
    if exprStructuralEquivalent(branch[i][1].skipHiddenAddr, moveTarget,
                                strictSymEquality = true):
      result = true
      matches.incl i

proc intersect(summary: var seq[PNode]; branch: seq[PNode]) =
  # keep all 'wasMoved(x)' calls in summary that are also in 'branch':
  var i = 0
  var matches = initIntSet()
  while i < summary.len:
    if wasMovedTarget(matches, branch, summary[i][1].skipHiddenAddr):
      inc i
    else:
      summary.del i
  for m in matches:
    summary.add branch[m]


proc invalidateWasMoved(c: var BasicBlock; x: PNode) =
  var i = 0
  while i < c.wasMovedLocs.len:
    if exprStructuralEquivalent(c.wasMovedLocs[i][1].skipHiddenAddr, x,
                                strictSymEquality = true):
      c.wasMovedLocs.del i
    else:
      inc i

proc wasMovedDestroyPair(c: var Con; b: var BasicBlock; d: PNode) =
  var i = 0
  while i < b.wasMovedLocs.len:
    if exprStructuralEquivalent(b.wasMovedLocs[i][1].skipHiddenAddr, d[1].skipHiddenAddr,
                                strictSymEquality = true):
      b.wasMovedLocs[i].flags.incl nfMarkForDeletion
      c.somethingTodo = true
      d.flags.incl nfMarkForDeletion
      b.wasMovedLocs.del i
    else:
      inc i

proc analyse(c: var Con; b: var BasicBlock; n: PNode) =
  case n.kind
  of nkCallKinds:
    var special = false
    var reverse = false
    if n[0].kind == nkSym:
      let s = n[0].sym
      let name = s.name.s.normalize
      if name == "=wasmoved":
        b.wasMovedLocs.add n
        special = true
      elif name == "=destroy":
        if c.inFinally > 0 and (b.hasReturn or b.hasBreak):
          discard "cannot optimize away the destructor"
        else:
          c.wasMovedDestroyPair b, n
        special = true
      elif name == "=sink":
        reverse = true

    if not special:
      if not reverse:
        for i in 0 ..< n.len:
          analyse(c, b, n[i])
      else:
        #[ Test destructor/tmatrix.test3:
        Prevent this from being elided. We should probably
        find a better solution...

            `=sink`(b, -
              let blitTmp = b;
              wasMoved(b);
              blitTmp + a)
            `=destroy`(b)

        ]#
        for i in countdown(n.len-1, 0):
          analyse(c, b, n[i])
      if canRaise(n[0]): returnStmt(b)

  of nkSym:
    # any usage of the location before destruction implies we
    # cannot elide the 'wasMoved(x)':
    b.invalidateWasMoved n
    b.symToDel.add n

  of nkNone..pred(nkSym), succ(nkSym)..nkNilLit, nkTypeSection, nkProcDef, nkConverterDef,
      nkMethodDef, nkIteratorDef, nkMacroDef, nkTemplateDef, nkLambda, nkDo,
      nkFuncDef, nkConstSection, nkConstDef, nkIncludeStmt, nkImportStmt,
      nkExportStmt, nkPragma, nkCommentStmt, nkBreakState,
      nkTypeOfExpr, nkMixinStmt, nkBindStmt:
    discard "do not follow the construct"

  of nkAsgn, nkFastAsgn, nkSinkAsgn:
    # reverse order, see remark for `=sink`:
    analyse(c, b, n[1])
    analyse(c, b, n[0])

  of nkIfStmt, nkIfExpr:
    let isExhaustive = n[^1].kind in {nkElse, nkElseExpr}
    var wasMovedSet: seq[PNode] = @[]

    for i in 0 ..< n.len:
      var branch = nestedBlock(b, n[i].kind)

      analyse(c, branch, n[i])
      mergeBasicBlockInfo(b, branch)
      if isExhaustive:
        if i == 0:
          wasMovedSet = move(branch.wasMovedLocs)
        else:
          wasMovedSet.intersect(branch.wasMovedLocs)
    for i in 0..<wasMovedSet.len:
      b.wasMovedLocs.add wasMovedSet[i]

  of nkCaseStmt:
    let isExhaustive = skipTypes(n[0].typ,
      abstractVarRange-{tyTypeDesc}).kind notin {tyFloat..tyFloat128, tyString, tyCstring} or
      n[^1].kind == nkElse

    analyse(c, b, n[0])

    var wasMovedSet: seq[PNode] = @[]

    for i in 1 ..< n.len:
      var branch = nestedBlock(b, n[i].kind)

      analyse(c, branch, n[i])
      mergeBasicBlockInfo(b, branch)
      if isExhaustive:
        if i == 1:
          wasMovedSet = move(branch.wasMovedLocs)
        else:
          wasMovedSet.intersect(branch.wasMovedLocs)
    for i in 0..<wasMovedSet.len:
      b.wasMovedLocs.add wasMovedSet[i]

  of nkTryStmt:
    for i in 0 ..< n.len:
      var tryBody = nestedBlock(b, nkTryStmt)

      analyse(c, tryBody, n[i])
      mergeBasicBlockInfo(b, tryBody)

  of nkWhileStmt:
    analyse(c, b, n[0])
    var loopBody = nestedBlock(b, nkWhileStmt)
    analyse(c, loopBody, n[1])
    mergeBasicBlockInfo(b, loopBody)

  of nkBlockStmt, nkBlockExpr:
    var blockBody = nestedBlock(b, n.kind)
    if n[0].kind == nkSym:
      blockBody.label = n[0].sym
    analyse(c, blockBody, n[1])
    mergeBasicBlockInfo(b, blockBody)

  of nkBreakStmt:
    breakStmt(b, n[0])

  of nkReturnStmt, nkRaiseStmt:
    for child in n: analyse(c, b, child)
    returnStmt(b)

  of nkFinally:
    inc c.inFinally
    for child in n: analyse(c, b, child)
    dec c.inFinally

  else:
    for child in n: analyse(c, b, child)

proc opt(c: Con; n, parent: PNode; parentPos: int) =
  template recurse() =
    let x = shallowCopy(n)
    for i in 0 ..< n.len:
      opt(c, n[i], x, i)
    parent[parentPos] = x

  case n.kind
  of nkCallKinds:
    if nfMarkForDeletion in n.flags:
      parent[parentPos] = newNodeI(nkEmpty, n.info)
    else:
      recurse()

  of nkNone..nkNilLit, nkTypeSection, nkProcDef, nkConverterDef,
      nkMethodDef, nkIteratorDef, nkMacroDef, nkTemplateDef, nkLambda, nkDo,
      nkFuncDef, nkConstSection, nkConstDef, nkIncludeStmt, nkImportStmt,
      nkExportStmt, nkPragma, nkCommentStmt, nkBreakState, nkTypeOfExpr,
      nkMixinStmt, nkBindStmt:
    parent[parentPos] = n

  else:
    recurse()


proc optimize*(n: PNode): PNode =
  # optimize away simple 'wasMoved(x); destroy(x)' pairs.
  #[ Unfortunately this optimization is only really safe when no exceptions
     are possible, see for example:

  proc main(inp: string; cond: bool) =
    if cond:
      try:
        var s = ["hi", inp & "more"]
        for i in 0..4:
          use s
        consume(s)
        wasMoved(s)
      finally:
        destroy(s)

    Now assume 'use' raises, then we shouldn't do the 'wasMoved(s)'
  ]#
  var c: Con = Con()
  var b: BasicBlock = default(BasicBlock)
  analyse(c, b, n)
  if c.somethingTodo:
    result = shallowCopy(n)
    for i in 0 ..< n.safeLen:
      opt(c, n[i], result, i)
  else:
    result = n
