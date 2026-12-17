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
  ast, renderer, idents, options, int128, types, wordrecg

from astalgo import isDiscriminantField
from magicsys import sysTypeFromName
from modulegraphs import ModuleGraph
from pragmas import pragmaToOptions
from trees import exprStructuralEquivalent, getMagic, getRoot, whichPragma

import std/[strutils, intsets, tables]

# The optional pair optimization below cannot decide whether an unavailable
# destructor is needed. In particular a call can raise *after* taking a sink
# argument, and removing the reset itself isn't always legal. Check the
# lowered scope, before optimization, only for locations with an error hook.
type
  BuiltinDefects* = ref object
    checks: Table[pointer, seq[PType]] # by lowered node
    base: PType # `Defect`, which a `raises` list never mentions
  State = enum
    unreachable, empty, live, escaped # join with max: one live path needs cleanup
  Slot = object
    sym, wasMoved: PSym
    defects: BuiltinDefects
    probe: PNode
    probeState: ptr State
    probeAfterRhs: bool
  Exit = object
    kind: TNodeKind # return, raise, or break
    label: PSym
    exception: PType # nil for an unknown exception
    state: State

type Bounds = tuple[lo, hi: Int128]

proc bounds(conf: ConfigRef; n: PNode): Bounds =
  if n.kind in {nkCharLit..nkUInt64Lit}:
    let value = getOrdValue(n)
    return (value, value)
  result = (firstOrd(conf, n.typ), lastOrd(conf, n.typ))
  if n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and
      n[1].typ.isOrdinalType(allowEnumWithHoles = true):
    # Widening a Positive to int for `div`, for example, preserves its bounds.
    let source = conf.bounds(n[1])
    if result.lo <= source.lo and source.hi <= result.hi:
      result = source

proc canOverflow(conf: ConfigRef; n: PNode; magic: TMagic): bool =
  # Use the same result type as ccgexprs.binaryArithOverflow and genMagicExpr.
  # inc/dec check the target's range. Other operations have a separate range
  # check for a subsequent narrowing conversion.
  let t = if magic in {mInc, mDec}: n[1].typ.skipTypes(abstractVar)
          else: n.typ.skipTypes(abstractRange)
  if t.skipTypes({tyRange}).kind in {tyUInt..tyUInt64}: return false
  let lo = firstOrd(conf, t)
  let hi = lastOrd(conf, t)
  let a = conf.bounds(n[1])
  if magic in {mUnaryMinusI..mAbsI}: return a.lo <= lo
  let b = conf.bounds(n[2])
  case magic
  of mDivI: a.lo <= lo and b.lo <= -1 and b.hi >= -1
  of mAddI, mSucc, mInc: a.lo + b.lo < lo or a.hi + b.hi > hi
  of mSubI, mPred, mDec: a.lo - b.hi < lo or a.hi - b.lo > hi
  of mMulI:
    for product in [a.lo * b.lo, a.lo * b.hi, a.hi * b.lo, a.hi * b.hi]:
      if product < lo or product > hi: return true
    false
  else: false

proc canFailBounds(conf: ConfigRef; base, index: PNode; last: PNode = nil): bool =
  let t = base.typ.skipTypes(abstractPtrs + tyUserTypeClasses)
  if t.kind notin {tyArray, tyOpenArray, tyVarargs, tySequence, tyString}:
    return false # tuple, cstring or unchecked array
  let a = conf.bounds(index)
  let b = if last == nil: a else: conf.bounds(last)
  if last != nil and a.lo == a.hi and b.lo == b.hi and b.lo == a.lo - 1:
    return false # empty slice
  if t.kind == tyArray:
    let lo = firstOrd(conf, t)
    let hi = lastOrd(conf, t)
    return a.lo < lo or a.hi > hi or b.lo < lo or b.hi > hi or
      (last != nil and b.lo < a.hi - 1)
  if base.kind in nkStrKinds:
    return a.lo < 0 or a.hi >= base.strVal.len or b.lo < 0 or b.hi >= base.strVal.len
  result = true

proc builtinDefects*(g: ModuleGraph; body: PNode; options: TOptions): BuiltinDefects =
  # Codegen inserts these checks around expressions. Neither the callee's
  # effects nor canRaise(fn) describes them. Resolve options in lexical order
  # once, before walking individual scopes, loop back edges and finally paths.
  let defects = BuiltinDefects(base: sysTypeFromName(g, body.info, "Defect"))
  var opts = options
  var stack: seq[TOptions]
  var uncheckedAssign = false

  proc visit(n: PNode) =
    template raises(name: string) =
      defects.checks.mgetOrPut(cast[pointer](n), @[]).add sysTypeFromName(g, n.info, name)
    case n.kind
    of nkPragma:
      for i, p in n:
        case whichPragma(p)
        of wPush:
          stack.add opts
          for arg in sonsFrom(n, i+1):
            if arg.kind in nkPragmaCallKinds and arg.len == 2 and arg[1].kind == nkIntLit:
              let flags = pragmaToOptions(whichPragma(arg[0]))
              if arg[1].intVal != 0: opts.incl flags
              else: opts.excl flags
        of wPop:
          if stack.len > 0: opts = stack.pop()
        else: discard
      return
    of nkPragmaBlock:
      let saved = uncheckedAssign
      for p in n[0]:
        if whichPragma(p) == wCast and whichPragma(p[1]) == wUncheckedAssign:
          uncheckedAssign = true
      visit(n.lastSon)
      uncheckedAssign = saved
      return
    of nkWhenStmt:
      visit(n[1][0])
      return
    of nkSym, nodesToIgnoreSet - {nkPragma}: return
    of nkCallKinds:
      let magic = n.getMagic
      case magic
      of mUnaryMinusI..mAbsI, mAddI..mPred, mInc, mDec, mDivU, mModU:
        if optOverflowCheck in opts:
          if magic in {mDivI, mModI, mDivU, mModU}:
            let divisor = g.config.bounds(n[2])
            if divisor.lo <= 0 and divisor.hi >= 0: raises "DivByZeroDefect"
          if magic notin {mModI, mDivU, mModU} and g.config.canOverflow(n, magic):
            raises "OverflowDefect"
      of mAddF64..mDivF64:
        if optNaNCheck in opts: raises "FloatInvalidOpDefect"
        if optInfCheck in opts:
          raises "FloatOverflowDefect"
          raises "FloatUnderflowDefect"
      of mSlice:
        if optBoundsCheck in opts and g.config.canFailBounds(n[1], n[2], n[3]):
          raises "IndexDefect"
      else: discard
    of nkChckRange, nkChckRange64, nkChckRangeF:
      if optRangeCheck in opts and (n.typ.skipTypes(abstractVar).kind notin {tyUInt..tyUInt64} or
          checkUnsignedConversions in g.config.legacyFeatures):
        raises "RangeDefect"
    of nkBracketExpr:
      if optBoundsCheck in opts and n.len == 2 and g.config.canFailBounds(n[0], n[1]):
        raises "IndexDefect"
    of nkCheckedFieldExpr:
      if optFieldCheck in opts: raises "FieldDefect"
    of nkAsgn, nkFastAsgn, nkSinkAsgn:
      if optFieldCheck in opts and not uncheckedAssign and isDiscriminantField(n[0]):
        raises "FieldDefect"
      if optObjCheck in opts and n[0].typ != nil:
        let t = n[0].typ.skipTypes(abstractVar)
        # Object parameters and references can hold a subtype at runtime.
        let source = n[1]
        if not isFinal(t) and (source.kind in {nkObjDownConv, nkDerefExpr, nkHiddenDeref} or
            (source.kind == nkSym and source.sym.kind == skParam)):
          raises "ObjectAssignmentDefect"
    of nkObjUpConv:
      if optObjCheck in opts and not isObjLackingTypeField(n.typ.skipTypes(abstractPtrs)):
        raises "ObjectConversionDefect"
    of nkDerefExpr, nkHiddenDeref:
      # segfaults can translate a nil access to a Defect independently of
      # --checks. Implicit dereferences of var/lent parameters are safe.
      let t = n[0].typ.skipTypes(abstractInst)
      if t.kind in {tyPtr, tyRef} and tfNotNil notin t.flags and
          nfFreshDeref notin n.flags and n[0].kind notin {nkAddr, nkHiddenAddr, nkObjConstr}:
        raises "NilAccessDefect"
    else: discard
    for child in n: visit(child)

  visit(body)
  result = defects

proc addExit(exits: var seq[Exit]; path: Exit) =
  if path.state == unreachable: return
  for e in exits.mitems:
    if e.kind == path.kind and e.label == path.label and e.exception == path.exception:
      e.state = max(e.state, path.state)
      return
  exits.add path

proc addRaises(exits: var seq[Exit]; fn: PNode; state: State; defect: PType) =
  # As in ccgcalls.canRaiseDisp, the runtime helpers inserted by lowering
  # (notably raiseDefect in a bare except) don't propagate an exception.
  if fn.kind == nkSym and fn.sym.magic == mNone:
    if fn.sym.kind == skMethod:
      exits.addExit Exit(kind: nkRaiseStmt, state: state)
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
            exits.addExit Exit(kind: nkRaiseStmt, state: state, exception: exc.typ)
          # Defects are deliberately omitted from `raises` (see
          # sempass2.addRaiseEffect). A handler for the listed exceptions
          # doesn't catch them.
          exits.addExit Exit(kind: nkRaiseStmt, state: state, exception: defect)
          return
    exits.addExit Exit(kind: nkRaiseStmt, state: state)
  elif fn.kind != nkSym or fn.sym.magic == mNone:
    # Only sfNeverRaises rules out a Defect behind an empty exception list.
    # This includes generated hooks with an object assignment check (#7002)
    # and any value of a procedure type, whose target is unknown here.
    exits.addExit Exit(kind: nkRaiseStmt, state: state, exception: defect)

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
      exits.addRaises(n[0], result, slot.defects.base)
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
      exits.addRaises(n[0], result, slot.defects.base)
  of nkAsgn, nkFastAsgn, nkSinkAsgn:
    # Evaluating the address (including index and field checks) precedes
    # the RHS. Only a completed store gives the destination a new value.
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
    exits.addExit Exit(kind: n.kind, state: result, label: if n[0].kind == nkSym: n[0].sym else: nil)
    result = unreachable
  of nkReturnStmt, nkRaiseStmt:
    step(n[0])
    exits.addExit Exit(kind: n.kind, state: result, exception: if n.kind == nkRaiseStmt: n[0].typ else: nil)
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

  # A check runs after evaluating its operands. Keep empty paths too:
  # a checked later argument can interrupt a pending sink transfer.
  for exc in slot.defects.checks.getOrDefault(cast[pointer](n)):
    exits.addExit Exit(kind: nkRaiseStmt, state: result, exception: exc)

proc needsDestroy*(body: PNode; sym, wasMoved: PSym; defects: BuiltinDefects): bool =
  var exits: seq[Exit] = @[]
  let slot = Slot(sym: sym, wasMoved: wasMoved, defects: defects)
  let start = if sym.kind == skParam or sfNoInit in sym.flags: live else: empty
  if slot.track(body, start, exits) >= live:
    return true
  for e in exits:
    if e.state >= live: return true
  result = false

proc emptyBefore*(body: PNode; sym, wasMoved: PSym; defects: BuiltinDefects;
                  probe: PNode; afterRhs = false): bool =
  var state = unreachable
  var exits: seq[Exit] = @[]
  let slot = Slot(sym: sym, wasMoved: wasMoved, defects: defects,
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
