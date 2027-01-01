#
#
#           The Nim Compiler
#        (c) Copyright 2020 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## New styled concepts for Nim. See https://github.com/nim-lang/RFCs/issues/168
## for details. Note this is a first implementation and only the "Concept matching"
## section has been implemented.

import ast, semdata, lookups, lineinfos, idents, msgs, renderer, types,
  layeredtable, semtypinst, options, trees

import std/[sets, intsets]

when defined(nimPreviewSlimSystem):
  import std/assertions

const
  logBindings = when defined(debugConcepts): true else: false

## Code dealing with Concept declarations
## --------------------------------------

proc declareSelf(c: PContext; info: TLineInfo) =
  ## Adds the magical 'Self' symbols to the current scope.
  let ow = getCurrOwner(c)
  let s = newSym(skType, getIdent(c.cache, "Self"), c.idgen, ow, info)
  s.typ = newType(tyTypeDesc, c.idgen, ow)
  s.typ.incl {tfUnresolved, tfPacked}
  s.typ.add newType(tyEmpty, c.idgen, ow)
  addDecl(c, s, info)

proc conceptBody*(n: PType): PNode = n.n.lastSon

proc sameConceptDef(a, b: PNode): bool =
  if a.kind != b.kind: return false
  if a.len <= namePos or b.len <= namePos: return false
  if a[namePos].kind != nkSym or b[namePos].kind != nkSym: return false
  if a[namePos].sym.name.id != b[namePos].sym.name.id: return false
  let at = a[namePos].sym.typ
  let bt = b[namePos].sym.typ
  if at == nil or bt == nil: return at == bt
  if at.flags != bt.flags: return false
  if not sameType(at, bt, {ExactTypeDescValues}): return false
  if at.n != nil and bt.n != nil and at.n.len > 0 and bt.n.len > 0:
    if not exprStructuralEquivalent(at.n[0], bt.n[0]):
      return false
  result = true

proc addConceptDef(body: PNode; defNode: PNode) =
  for existing in body:
    if sameConceptDef(existing, defNode):
      return
  body.add defNode

proc substConceptDef(c: PContext; fdef: PNode; invocation: PType; info: TLineInfo): PNode =
  if invocation == nil or invocation.kind notin {tyGenericInvocation, tyGenericInst}:
    return fdef
  let genBody = invocation.base
  if genBody.kind != tyGenericBody:
    return fdef
  var typeMap = initLayeredTypeMap()
  let lastIdx = invocation.kidsLen - ord(invocation.kind == tyGenericInst)
  var mappedAny = false
  for i in FirstGenericParamAt ..< lastIdx:
    let paramIdx = i - FirstGenericParamAt
    if paramIdx < genBody.kidsLen - 1 and invocation[i] != nil and invocation[i].kind != tyVoid:
      typeMap.put(genBody[paramIdx], invocation[i])
      mappedAny = true
  if not mappedAny:
    return fdef

  var cl = initTypeVars(c, typeMap, info, nil)
  cl.allowMetaTypes = true
  let origSym = fdef[namePos].sym
  let origType = origSym.typ
  var newType = instCopyType(cl, origType)
  if origType.n != nil:
    let origParams = origType.n
    newType.n = origParams.shallowCopy
    if origParams.len > 0:
      newType.n[0] = origParams[0].copyTree
    for i in 1 ..< origParams.len:
      if origParams[i].kind == nkSym:
        let oldParam = origParams[i].sym
        let newParamType = replaceTypeVarsT(cl, oldParam.typ)
        let newParam = copySym(oldParam, c.idgen)
        newParam.typ = newParamType
        newType.n[i] = newSymNode(newParam, origParams[i].info)
        newType.n[i].typ = newParamType
        if i < newType.len:
          newType[i] = newParamType
        propagateToOwner(newType, newParamType)
      else:
        newType.n[i] = origParams[i]
        if i < newType.len:
          newType[i] = replaceTypeVarsT(cl, newType[i])
          propagateToOwner(newType, newType[i])
  if newType.returnType != nil:
    let ret = replaceTypeVarsT(cl, newType.returnType)
    newType.setReturnType ret
    propagateToOwner(newType, ret)

  let newSym = copySym(origSym, c.idgen)
  newSym.typ = newType
  result = shallowCopy(fdef)
  for i in 0 ..< fdef.len:
    result[i] = fdef[i]
  result[namePos] = newSymNode(newSym, fdef[namePos].info)

proc collectParentDefs(c: PContext; concpt, ptyp: PType; pinfo: TLineInfo;
                       body: PNode; visited: var IntSet;
                       needsForwardUpdate: var bool;
                       outerInvocations: seq[PType] = @[]) =
  if ptyp.isNil: return
  let t = ptyp.skipTypes({tyAlias})
  case t.kind
  of tyError:
    return
  of tyForward:
    needsForwardUpdate = true
    return
  of tyGenericBody:
    localError(c.config, pinfo,
      "cannot instantiate: '" & typeToString(t, preferDesc) & "'; Maybe generic arguments are missing?")
    return
  else:
    discard

  var invocation: PType = nil
  var baseConcept = t
  if t.kind in {tyGenericInvocation, tyGenericInst}:
    if t[0].kind == tyForward:
      needsForwardUpdate = true
      return
    invocation = t
    baseConcept = t.reduceToBase

  if baseConcept.kind == tyForward:
    needsForwardUpdate = true
    return
  if baseConcept.kind != tyConcept:
    localError(c.config, pinfo,
      "new-styled concept can only inherit from new-styled concepts, got: '" & typeToString(ptyp) & "'")
    return

  if baseConcept == concpt or baseConcept.id in visited or baseConcept.n.isNil:
    let name = if concpt != nil and concpt.sym != nil: concpt.sym.name.s else: typeToString(concpt)
    localError(c.config, pinfo, "illegal recursion in concept '" & name & "'")
    return

  visited.incl baseConcept.id
  var nextInvocations: seq[PType] = @[]
  if invocation != nil:
    nextInvocations.add invocation
  for inv in outerInvocations:
    nextInvocations.add inv
  if baseConcept.n.len >= 3 and baseConcept.n[2].kind == nkOfInherit:
    for grandNode in baseConcept.n[2]:
      collectParentDefs(c, concpt, grandNode.typ, pinfo, body, visited,
                        needsForwardUpdate, nextInvocations)

  let pbody = baseConcept.conceptBody
  for fdef in pbody:
    var d = fdef
    for inv in nextInvocations:
      d = substConceptDef(c, d, inv, pinfo)
    addConceptDef(body, d)
  visited.excl baseConcept.id

proc collectOwnConceptDefs(c: PContext; n: PNode; body: PNode) =
  case n.kind
  of nkStmtList, nkStmtListExpr:
    for i in 0..<n.len:
      collectOwnConceptDefs(c, n[i], body)
  of nkProcDef..nkIteratorDef, nkFuncDef:
    let semmed =
      if n.len > namePos and n[namePos].kind == nkSym: n
      else: c.semExpr(c, n, {efWantStmt})
    addConceptDef(body, semmed)
  of nkCommentStmt, nkEmpty:
    discard
  else:
    localError(c.config, n.info, "unexpected construct in the new-styled concept: " & renderTree(n))

proc semConceptDeclaration*(c: PContext; n: PNode; concpt: PType;
                            parentTypes: openArray[PType];
                            parentNodes: openArray[PNode];
                            needsForwardUpdate: var bool): PNode =
  ## Semantic checking for the concept declaration. Runs
  ## when we process the concept itself, not its matching process.
  assert n.kind == nkTypeClassTy
  result = shallowCopy(n)
  result[0] = n[0]
  result[1] = n[1]
  result[2] = c.graph.emptyNode

  let body = newNodeI(nkStmtList, n.info)
  incl body.flags, nfSem

  var visited = initIntSet()
  var parentNeedsForward = false
  if parentTypes.len > 0:
    for i in 0..<parentTypes.len:
      let pinfo = if i < parentNodes.len: parentNodes[i].info else: n.info
      var itemForward = false
      collectParentDefs(c, concpt, parentTypes[i], pinfo, body, visited, itemForward)
      if itemForward:
        parentNeedsForward = true
  needsForwardUpdate = parentNeedsForward

  let ownBody = newNodeI(nkStmtList, n[^1].info)
  incl ownBody.flags, nfSem
  inc c.inConceptDecl
  openScope(c)
  declareSelf(c, n.info)
  collectOwnConceptDefs(c, n[^1], ownBody)
  rawCloseScope(c)
  dec c.inConceptDecl

  if parentNeedsForward:
    var inheritNode = newNodeI(nkOfInherit, n[2].info)
    for i in 0..<parentTypes.len:
      let pnode = if i < parentNodes.len: shallowCopy(parentNodes[i]) else: newNodeI(nkEmpty, n.info)
      pnode.typ = parentTypes[i]
      inheritNode.add pnode
    result[2] = inheritNode
    result[^1] = ownBody
  else:
    for d in ownBody:
      addConceptDef(body, d)
    result[^1] = body
    if n[2].kind == nkEmpty and body.len == 0:
      localError(c.config, n.info, "routine expected (empty new-styled concepts are not allowed)")

## Concept matching
## ----------------

type
  MatchFlags* = enum
    mfDontBind  # Do not export bindings from the concept match
    mfBindGenericParam  # Export inferred invocation parameters despite mfDontBind
    mfCheckGeneric  # formal <- formal comparison as opposed to formal <- operand

  ConceptTypePair = tuple[conceptId, typeId: ItemId]
    ## Pair of (concept type id, implementation type id) used for cycle detection

  MatchCon = object ## Context we pass around during concept matching.
    bindings: LayeredIdTable
    marker: HashSet[ConceptTypePair] ## Tracks (concept, type) pairs being checked to detect cycles.
    potentialImplementation: PType ## the concrete type that might match the concept we try to match.
    magic: TMagic  ## mArrGet and mArrPut is wrong in system.nim and
                   ## cannot be fixed that easily.
                   ## Thus we special case it here.
    concpt: PType  ## current concept being evaluated
    invocation: PType ## current generic concept invocation/instantiation, if any
    flags: set[MatchFlags]
    diagnostics: ptr seq[string] ## optional failure diagnostic collector

  MatchKind = enum
    mkNoMatch, mkSubset, mkSame

const
  asymmetricConceptParamMods = {tyVar, tySink, tyLent, tyOwned, tyAlias, tyInferred} # param modifiers that to not have to match implementation -> concept
  bindableTypes = {tyGenericParam, tyOr, tyTypeDesc}

proc conceptMatchNode(c: PContext; n: PNode; m: var MatchCon): bool

proc matchType(c: PContext; fo, ao: PType; m: var MatchCon): bool

proc matchReturnType(c: PContext; f, a: PType; m: var MatchCon): bool

proc processConcept(c: PContext; concpt, invocation: PType, bindings: var LayeredIdTable; m: var MatchCon): bool

proc existingBinding(m: MatchCon; key: PType): PType =
  ## checks if we bound the type variable 'key' already to some
  ## concrete type.
  result = m.bindings.lookup(key)
  if result == nil:
    result = key

const
    ignorableForArgType = {tyVar, tySink, tyLent, tyOwned, tyAlias, tyInferred}

proc unrollGenericParam(param: PType): PType =
  result = param.skipTypes(ignorableForArgType)
  while result.kind in {tyGenericParam, tyTypeDesc} and result.hasElementType and result.elementType.kind != tyNone:
    result = result.elementType

proc bindParam(c: PContext, m: var MatchCon; key, v: PType): bool {. discardable .} =
  if v.kind == tyTypeDesc:
    return false
  var value = unrollGenericParam(v)
  if value.kind == tyGenericParam:
    value = existingBinding(m, value)
    if value.kind == tyGenericParam:
      if value.hasElementType:
        value = value.elementType
      else:
        return true
  if value.kind == tyStatic:
    return false

  if m.magic in {mArrPut, mArrGet} and value.kind in arrPutGetMagicApplies:
    value = value.last
  
  let old = existingBinding(m, key)
  if old != key:
    # check previously bound value
    if not matchType(c, old, value, m):
      return false
  elif key.hasElementType and not key.elementType.isNil and key.elementType.kind != tyNone:
    # check constaint
    if matchType(c, unrollGenericParam(key), value, m) == false:
      return false
  
  when logBindings: echo "bind table adding '", key, "', ", value
  assert value != nil
  assert value.kind != tyVoid
  m.bindings.put(key, value)
  return true

proc defSignatureType(n: PNode): PType = n[0].sym.typ


proc acceptsAllTypes(t: PType): bool=
  result = false
  if t.kind == tyAnything:
    result = true
  elif t.kind == tyGenericParam:
    if tfImplicitTypeParam in t.flags:
      result = true
    if not t.hasElementType or t.elementType.kind == tyNone:
      result = true

proc procDefSignature(s: PSym): PNode {. deprecated .} = 
  var nc = s.ast.copyNode()
  for i in 0 .. 5:
    nc.add s.ast[i]
  nc

proc matchKids(c: PContext; f, a: PType; m: var MatchCon, start=0): bool=
  result = true
  for i in start ..< f.kidsLen - ord(f.kind in {tyGenericInst, tyGenericInvocation}):
    if not matchType(c, f[i], a[i], m): return false

iterator traverseTyOr(t: PType): PType {. closure .}=
  for i in t.kids:
    case i.kind:
    of tyGenericParam:
      if i.hasElementType:
        for s in traverseTyOr(i.elementType):
          yield s
      else:
        yield i
    else:
      yield i

proc matchConceptToImpl(c: PContext, f, potentialImpl: PType; m: var MatchCon): bool =
  assert not(potentialImpl.reduceToBase.kind == tyConcept)
  let concpt = f.reduceToBase

  # Handle self-referential concepts: when a concept references itself in its body
  # (e.g., `A = concept; proc test(x: Self, y: A)`), the inner type A has n=nil.
  # We detect this by checking if the concept has the same symbol name as the
  # one we're currently matching and has no body (n=nil).
  if concpt.n.isNil:
    if concpt.sym != nil and m.concpt.sym != nil and
       concpt.sym == m.concpt.sym:
      # Self-reference: check if potentialImpl matches what we're already checking
      return potentialImpl.id == m.potentialImplementation.id
    # Concept without body that's not a self-reference - cannot match
    return false

  # Cycle detection: track (concept, type) pairs to prevent infinite recursion.
  # Returns true on cycle (coinductive semantics) to support co-dependent concepts.
  let pair: ConceptTypePair = (concpt.bindingId, potentialImpl.bindingId)
  if pair in m.marker:
    return true
  m.marker.incl pair

  var efPot = potentialImpl
  if potentialImpl.isSelf:
    if m.concpt.n == concpt.n:
      m.marker.excl pair
      return true
    efPot = m.potentialImplementation

  var oldBindings = m.bindings
  m.bindings = newTypeMapLayer(m.bindings)
  let oldPotentialImplementation = m.potentialImplementation
  m.potentialImplementation = efPot
  let oldConcept = m.concpt
  m.concpt = concpt
  let oldInvocation = m.invocation

  var invocation: PType = nil
  if f.kind in {tyGenericInvocation, tyGenericInst}:
    invocation = f
  m.invocation = invocation
  result = processConcept(c, concpt, invocation, oldBindings, m)
  m.potentialImplementation = oldPotentialImplementation
  m.concpt = oldConcept
  m.invocation = oldInvocation
  m.bindings = oldBindings
  m.marker.excl pair

proc hasEffectListSpec(formal: PType): bool =
  if formal.n != nil and formal.n.len > 0 and
      formal.n[0].kind == nkEffectList and formal.n[0].len > 0:
    let spec = formal.n[0]
    for idx in [exceptionEffects, tagEffects, forbiddenEffects]:
      if idx < spec.len and not spec[idx].isNil and spec[idx].kind != nkArgList:
        return true
  result = false

proc matchEffects(c: PContext; formal, actual: PType;
                  candidateKind = skProc): bool =
  let
    needNoSideEffect = tfNoSideEffect in formal.flags
    needGcSafe = tfThread in formal.flags and optThreadAnalysis in c.config.globalOptions
    needEffectList = hasEffectListSpec(formal)
  if not needNoSideEffect and not needGcSafe and not needEffectList:
    return true
  if candidateKind in {skTemplate, skMacro}:
    return false
  if formal.kind != tyProc or actual.kind != tyProc:
    return false
  if needNoSideEffect and tfNoSideEffect notin actual.flags:
    return false
  if needGcSafe and actual.flags * {tfThread, tfNoSideEffect} == {}:
    return false
  if needEffectList:
    when useEffectSystem:
      if compatibleEffects(formal, actual) != efCompat:
        return false
  result = true

proc cmpConceptDefs(c: PContext, fn, an: PNode, m: var MatchCon): bool=
  if fn.kind != an.kind:
    if not (fn.kind in {nkProcDef, nkFuncDef} and an.kind in {nkProcDef, nkFuncDef}):
      return false
  if fn[namePos].sym.name != an[namePos].sym.name:
    return false
  let
    ft = fn.defSignatureType
    at = an.defSignatureType
  if ft.len != at.len:
    return false
  if not matchEffects(c, ft, at):
    return false

  let savedBindings = m.bindings
  m.bindings = m.bindings.newTypeMapLayer()
  for i in 1 ..< ft.n.len:
    let aType = at.n[i].typ
    let fType = ft.n[i].typ

    if aType.isSelf and fType.isSelf:
      continue

    if not matchType(c, fType, aType, m):
      m.bindings = savedBindings
      return false
  if not matchReturnType(c, ft.returnType, at.returnType, m):
    m.bindings = savedBindings
    return false
  result = true

proc conceptsMatch(c: PContext, fc, ac: PType; m: var MatchCon;
                   fInv: PType = nil, aInv: PType = nil): MatchKind =
  let hasFInv = fInv != nil and fInv.kind in {tyGenericInvocation, tyGenericInst}
  let hasAInv = aInv != nil and aInv.kind in {tyGenericInvocation, tyGenericInst}
  if fc.n == ac.n and not hasFInv and not hasAInv:
    return mkSame
  let
    fn = fc.conceptBody
    an = ac.conceptBody
  for fdef in fn:
    let fSub = if hasFInv: substConceptDef(c, fdef, fInv, fdef.info) else: fdef
    var match = false
    for ia, ndef in an:
      let aSub = if hasAInv: substConceptDef(c, ndef, aInv, ndef.info) else: ndef
      match = cmpConceptDefs(c, fSub, aSub, m)
      if match:
        break
    if not match:
      return mkNoMatch
  if fc.n == ac.n:
    return mkSame
  return mkSubset

proc isObjectSubtype(f, a: PType): bool =
  var t = a
  result = false
  while t != nil:
    t = t.baseClass
    if t == nil:
      break
    t = t.skipTypes({tyPtr,tyRef})
    if t == nil:
      break
    if t.kind != tyObject:
      break
    if sameObjectTypes(f, t):
      result = true
      break

proc matchType(c: PContext; fo, ao: PType; m: var MatchCon): bool =
  ## The heart of the concept matching process. 'f' is the formal parameter of some
  ## routine inside the concept that we're looking for. 'a' is the formal parameter
  ## of a routine that might match.
  
  var
    a = ao
    f = fo
  if f.isSelf and a.isSelf:
    return true
  if a.isSelf:
    if m.magic in {mArrPut, mArrGet}:
      return false
    a = m.potentialImplementation
  if a.kind in bindableTypes:
    a = existingBinding(m, ao)
    if a == ao and a.kind == tyGenericParam and a.hasElementType and a.elementType.kind != tyNone:
      a = a.elementType
  
  if f.isConcept:
    if a.acceptsAllTypes:
      return false
    let aSkipped = a.skipTypes(ignorableForArgType)
    if aSkipped.isConcept:
      # if f is a subset of a then any match to a will also match f. Not the other way around
      let fInv = if aSkipped.kind in {tyGenericInvocation, tyGenericInst}: aSkipped else: nil
      let aInv = if f.kind in {tyGenericInvocation, tyGenericInst}: f else: nil
      return conceptsMatch(c, aSkipped.reduceToBase, f.reduceToBase, m, fInv, aInv) >= mkSubset
    else:
      return matchConceptToImpl(c, f, a, m)
  
  result = false

  case f.kind
  of tyAlias:
    result = matchType(c, f.skipModifier, a, m)
  of tyTypeDesc:
    if isSelf(f):
      if m.magic in {mArrPut, mArrGet}:
        if m.potentialImplementation.reduceToBase.kind in arrPutGetMagicApplies:
          bindParam(c, m, a, last m.potentialImplementation)
          result = true
      else:
        result = matchType(c, a.skipTypes(ignorableForArgType), m.potentialImplementation, m)
    else:
      if a.kind == tyTypeDesc:
        if not(a.hasElementType) or a.elementType.kind == tyNone:
          result = true
        elif f.hasElementType:
          result = matchType(c, f.elementType, a.elementType, m)
  of tyVar, tySink, tyLent, tyOwned:
    # modifiers in the concept must be there in the actual implementation
    # too but not vice versa.
    if a.kind == f.kind:
      result = matchType(c, f.elementType, a.elementType, m)
    elif m.magic == mArrPut:
      result = matchType(c, f.elementType, a, m)
  of tyEnum, tyObject, tyDistinct:
    if a.kind in ignorableForArgType:
      result = matchType(c, f, a.skipTypes(ignorableForArgType), m)
    else:
      if a.kind == tyGenericInst:
        # tyOr does this to generic typeclasses
        result = a.base.sym == f.sym
      else:
        result = sameType(f, a)
      if not result and f.kind == tyObject and a.kind == tyObject:
        result = isObjectSubtype(f, a)
  of tyEmpty, tyString, tyCstring, tyPointer, tyNil, tyUntyped, tyTyped, tyVoid:
    result = a.skipTypes(ignorableForArgType).kind == f.kind
  of tyBool, tyChar, tyInt..tyUInt64:
    let ak = a.skipTypes(ignorableForArgType)
    result = ak.kind == f.kind or ak.kind == tyOrdinal or
      (ak.kind == tyGenericParam and ak.hasElementType and ak.elementType.kind == tyOrdinal)
  of tyArray, tyTuple, tyVarargs, tyOpenArray, tyRange, tySequence, tyRef, tyPtr:
    if f.kind == tyArray and f.kidsLen == 3 and a.kind == tyArray:
      # XXX: this is a work-around!
      # system.nim creates these for the magic array typeclass
      result = true
    else:
      let ak = a.skipTypes(ignorableForArgType - {f.kind})
      if ak.kind == f.kind:
        if f.base.kind == tyNone:
          result = true
        elif f.kidsLen == ak.kidsLen:
          result = matchKids(c, f, ak, m)
  of tyGenericInvocation, tyGenericInst:
    result = false
    var rf = f
    while rf.isGenericAlias:
      rf = rf.skipGenericAlias
    var ea = a.skipTypes(ignorableForArgType)
    while ea.isGenericAlias:
      ea = ea.skipGenericAlias
    if rf.kind notin {tyGenericInvocation, tyGenericInst}:
      return matchType(c, rf, ea, m)
    if ea.kind in {tyGenericInst, tyGenericInvocation}:
      var
        k1 = rf.kidsLen - ord(rf.kind == tyGenericInst)
        k2 = ea.kidsLen - ord(ea.kind == tyGenericInst)
      if sameType(rf.genericHead, ea.genericHead) and k1 == k2:
        result = true
        for i in 1 ..< k2:
          if not matchType(c, rf[i], ea[i], m):
            result = false
            break
      elif rf.kind == tyGenericInvocation and
          rf.base.kind == tyGenericBody and
          rf.base.last.kind in {tyGenericInvocation, tyGenericInst, tyAlias}:
        # Generic type alias in a concept signature (e.g. `Slice[S]` aliasing
        # `HSlice[T, T]`): expand into its aliased target inside a scoped layer
        # so alias parameters do not leak, then propagate bindings back.
        let body = rf.base
        let savedLayer = m.bindings
        m.bindings = m.bindings.newTypeMapLayer()
        var ok = true
        for i in 1 ..< len(rf):
          if not bindParam(c, m, body[i-1], rf[i]):
            ok = false
            break
        if ok:
          result = matchType(c, body.last, ea, m)
        if result:
          var back: seq[(PType, PType)] = @[]
          for i in 1 ..< len(rf):
            let bv = m.bindings.lookup(body[i-1])
            if bv != nil:
              back.add (rf[i], bv)
          m.bindings = savedLayer
          for (param, val) in back:
            if not matchType(c, param, val, m):
              result = false
              break
        else:
          m.bindings = savedLayer
    elif rf.kind == tyGenericInvocation:
      # bind potential generic constraints into body
      let body = rf.base
      for i in 1 ..< len(rf):
        bindParam(c,m,body[i-1], rf[i])
      result = matchType(c, body, a, m)
    else: # tyGenericInst
      result = matchType(c, rf.last, a, m)
  of tyOrdinal:
    result = isOrdinalType(a, allowEnumWithHoles = false) or a.kind == tyGenericParam
  of tyStatic:
    var scomp = f.base
    if scomp.kind == tyGenericParam:
      if f.base.kidsLen > 0:
        scomp = scomp.base
    if a.kind == tyStatic:
      result = matchType(c, scomp, a.base, m)
    else:
      result = matchType(c, scomp, a, m)
  of tyGenericParam:
    if a.acceptsAllTypes:
      discard bindParam(c, m, f, a)
      result = f.acceptsAllTypes
    else:
      result = bindParam(c, m, f, a)
  of tyAnything:
    result = true
  of tyNot:
    if a.kind == tyNot:
      result = matchType(c, f.elementType, a.elementType, m)
    else:
      let savedDiag = m.diagnostics
      m.diagnostics = nil
      m.bindings = m.bindings.newTypeMapLayer()
      result = not matchType(c, f.elementType, a, m)
      m.bindings.setToPreviousLayer()
      m.diagnostics = savedDiag
  of tyAnd:
    m.bindings = m.bindings.newTypeMapLayer()
    result = true
    for ff in traverseTyOr(f):
      let r = matchType(c, ff, a, m)
      if not r:
        m.bindings.setToPreviousLayer()
        result = false
        break
  of tyGenericBody:
    var ak = a
    if a.kind == tyGenericBody:
      ak = last(a)
    result = matchType(c, last(f), ak, m)
  of tyCompositeTypeClass:
    if a.kind == tyCompositeTypeClass:
      result = matchKids(c, f, a, m)
    else:
      result = matchType(c, last(f), a, m)
  of tyBuiltInTypeClass:
    let target = f.genericHead.kind
    result = a.skipTypes(ignorableForArgType).reduceToBase.kind == target
  of tyOr:
    if a.kind == tyOr:
      var covered = 0
      for ff in traverseTyOr(f):
        for aa in traverseTyOr(a):
          m.bindings = m.bindings.newTypeMapLayer()
          let r = matchType(c, ff, aa, m)
          if r:
            inc covered
            break
          m.bindings.setToPreviousLayer()

      result = covered >= a.kidsLen
    else:
      let savedDiagLen = if m.diagnostics != nil: m.diagnostics[].len else: 0
      for ff in f.kids:
        m.bindings = m.bindings.newTypeMapLayer()
        result = matchType(c, ff, a, m)
        if result:
          if m.diagnostics != nil:
            m.diagnostics[].setLen(savedDiagLen)
          break # and remember the binding!
        m.bindings.setToPreviousLayer()
  of tySet:
    result = false
    if a.kind == tySet:
      result = matchType(c, f.elementType, a.elementType, m)
  else:
    result = false
  if result and ao.kind == tyGenericParam:
    let bf = if f.isSelf: m.potentialImplementation else: f
    if bindParam(c, m, ao, bf):
      when logBindings: echo " ^ reverse binding"

const
  requiredParamModifiers = {tyVar, tySink, tyLent, tyOwned}

proc checkConstraint(c: PContext; f, a: PType; m: var MatchCon): bool =
  let
    ef = f.skipTypes({tyAlias, tyInferred})
    ea = a.skipTypes({tyAlias, tyInferred})
  if ef.kind in requiredParamModifiers:
    # A mode modifier required by the concept (`var`, `sink`, `lent`, `owned`)
    # must also be present on the candidate; the reverse comparison below must
    # not bypass it by stripping `ef`'s modifier.
    if ea.kind == ef.kind:
      return checkConstraint(c, ef.elementType, ea.elementType, m)
    elif m.magic == mArrPut and ef.kind == tyVar:
      return checkConstraint(c, ef.elementType, ea, m)
    else:
      return false
  let savedBindings = m.bindings
  m.bindings = m.bindings.newTypeMapLayer()
  if matchType(c, f, a, m):
    return true
  m.bindings = savedBindings
  m.bindings = m.bindings.newTypeMapLayer()
  if matchType(c, a, f, m):
    return true
  m.bindings = savedBindings
  result = false

proc matchReturnType(c: PContext; f, a: PType; m: var MatchCon): bool =
  ## Like 'matchType' but with extra logic dealing with proc return types
  ## which can be nil or the 'void' type.
  if f.isEmptyType:
    result = a.isEmptyType
  elif a == nil:
    result = false
  else:
    result = checkConstraint(c, f, a, m)

proc matchSym(c: PContext; candidate: PSym, n: PNode; m: var MatchCon): bool =
  ## Checks if 'candidate' matches 'n' from the concept body. 'n' is a nkProcDef
  ## or similar.

  let formalType = defSignatureType(n)
  let can = candidate.typ.n
  let con = formalType.n
  if can.len < con.len:
    # too few arguments, cannot be a match:
    return false

  if can.len > con.len:
    # too many arguments (not optional)
    for i in con.len ..< can.len:
      if can[i].sym.ast == nil:
        return false

  if not matchEffects(c, formalType, candidate.typ, candidate.kind):
    return false

  # watch out: only add bindings after a completely successful match.
  let savedBindings = m.bindings
  m.bindings = m.bindings.newTypeMapLayer()

  when defined(debugConcepts):
    echo "considering: ", renderTree(candidate.procDefSignature), " ", candidate.magic

  let common = min(can.len, con.len)
  for i in 1 ..< common:
    if not checkConstraint(c, con[i].typ, can[i].typ, m):
      m.bindings = savedBindings
      return false

  if not matchReturnType(c, formalType.returnType, candidate.typ.returnType, m):
    m.bindings = savedBindings
    return false

  # all other parameters have to be optional parameters:
  for i in common ..< can.len:
    assert can[i].kind == nkSym
    if can[i].sym.ast == nil:
      # has too many arguments one of which is not optional:
      m.bindings = savedBindings
      return false

  return true

proc formatConceptType(t: PType; m: MatchCon): string =
  if t == nil or t.kind == tyVoid:
    return "void"
  if t.isSelf:
    return typeToString(m.potentialImplementation)
  case t.kind
  of tyVar: return "var " & formatConceptType(t.elementType, m)
  of tySink: return "sink " & formatConceptType(t.elementType, m)
  of tyLent: return "lent " & formatConceptType(t.elementType, m)
  of tyOwned: return "owned " & formatConceptType(t.elementType, m)
  of tyGenericParam:
    let bound = m.bindings.lookup(t)
    if bound != nil and bound != t:
      return formatConceptType(bound, m)
    return typeToString(t)
  of tyAlias:
    return formatConceptType(t.skipModifier, m)
  else:
    return typeToString(t)

proc routineKindName(k: TNodeKind): string =
  case k
  of nkFuncDef: "func"
  of nkIteratorDef: "iterator"
  of nkTemplateDef: "template"
  of nkMacroDef: "macro"
  of nkMethodDef: "method"
  of nkConverterDef: "converter"
  else: "proc"

proc symKindName(k: TSymKind): string =
  case k
  of skFunc: "func"
  of skIterator: "iterator"
  of skTemplate: "template"
  of skMacro: "macro"
  of skMethod: "method"
  of skConverter: "converter"
  else: "proc"

proc formatConceptReq(n: PNode; m: MatchCon): string =
  let sym = n[namePos].sym
  let formalType = defSignatureType(n)
  result = routineKindName(n.kind) & " " & sym.name.s & "("
  if formalType != nil and formalType.n != nil:
    for i in 1 ..< formalType.n.len:
      if i > 1: result.add ", "
      let p = formalType.n[i]
      if p.kind == nkSym:
        result.add p.sym.name.s & ": "
      result.add formatConceptType(p.typ, m)
  result.add ")"
  if formalType != nil and not formalType.returnType.isEmptyType:
    result.add ": " & formatConceptType(formalType.returnType, m)
  if formalType != nil and tfNoSideEffect in formalType.flags and n.kind != nkFuncDef:
    result.add " {.noSideEffect.}"

proc formatCandidateSig(candidate: PSym): string =
  result = symKindName(candidate.kind) & " " & candidate.name.s & "("
  if candidate.typ != nil and candidate.typ.n != nil:
    for i in 1 ..< candidate.typ.n.len:
      if i > 1: result.add ", "
      let p = candidate.typ.n[i]
      if p.kind == nkSym:
        result.add p.sym.name.s & ": "
      result.add typeToString(p.typ)
  result.add ")"
  if candidate.typ != nil and not candidate.typ.returnType.isEmptyType:
    result.add ": " & typeToString(candidate.typ.returnType)

proc candidateRelevantToImpl(candidate: PSym; m: MatchCon): bool =
  if candidate.typ == nil or candidate.typ.n == nil or m.potentialImplementation == nil:
    return false
  let impl = m.potentialImplementation.skipTypes(ignorableForArgType)
  for i in 1 ..< candidate.typ.n.len:
    let pt = candidate.typ.n[i].typ
    if pt == nil: continue
    let ps = pt.skipTypes(ignorableForArgType)
    if sameType(ps, impl):
      return true
    if impl.kind == tyGenericInst and ps.kind in {tyGenericInst, tyGenericInvocation} and
        sameType(ps.genericHead, impl.genericHead):
      return true
  let rt = candidate.typ.returnType
  if rt != nil and not rt.isEmptyType:
    if sameType(rt.skipTypes(ignorableForArgType), impl):
      return true
  result = false

proc diagnoseCandidateFailure(c: PContext; candidate: PSym; n: PNode; m: var MatchCon): string =
  let formalType = defSignatureType(n)
  if formalType == nil or formalType.n == nil or candidate.typ == nil or candidate.typ.n == nil:
    return "signature mismatch"
  let can = candidate.typ.n
  let con = formalType.n
  let expectedParams = con.len - 1
  let gotParams = can.len - 1
  if can.len < con.len:
    return "expected " & $expectedParams & " param(s), got " & $gotParams
  if can.len > con.len:
    for i in con.len ..< can.len:
      if can[i].kind == nkSym and can[i].sym.ast == nil:
        return "expected " & $expectedParams & " param(s), got " & $gotParams
  if not matchEffects(c, formalType, candidate.typ, candidate.kind):
    if candidate.kind in {skTemplate, skMacro}:
      return "template/macro cannot satisfy effect requirement"
    elif tfNoSideEffect in formalType.flags and tfNoSideEffect notin candidate.typ.flags:
      return "missing '{.noSideEffect.}'"
    elif tfThread in formalType.flags and optThreadAnalysis in c.config.globalOptions and
        candidate.typ.flags * {tfThread, tfNoSideEffect} == {}:
      return "missing '{.gcsafe.}'"
    else:
      return "incompatible effects"

  let savedBindings = m.bindings
  let savedDiag = m.diagnostics
  m.bindings = m.bindings.newTypeMapLayer()
  m.diagnostics = nil
  defer:
    m.bindings = savedBindings
    m.diagnostics = savedDiag

  let common = min(can.len, con.len)
  for i in 1 ..< common:
    if not checkConstraint(c, con[i].typ, can[i].typ, m):
      let pname = if con[i].kind == nkSym: " ('" & con[i].sym.name.s & "')" else: ""
      return "param " & $i & pname & ": expected '" &
        formatConceptType(con[i].typ, m) & "', got '" & typeToString(can[i].typ) & "'"

  if not matchReturnType(c, formalType.returnType, candidate.typ.returnType, m):
    let expRet = formatConceptType(formalType.returnType, m)
    let gotRet = if candidate.typ.returnType.isEmptyType: "void" else: typeToString(candidate.typ.returnType)
    return "return type: expected '" & expRet & "', got '" & gotRet & "'"

  result = "signature mismatch"

proc reportConceptMismatch(c: PContext; n: PNode; candidates: seq[PSym]; m: var MatchCon) =
  let conceptName =
    if m.invocation != nil: typeToString(m.invocation)
    elif m.concpt != nil and m.concpt.sym != nil: m.concpt.sym.name.s
    else: typeToString(m.concpt)
  let implName = typeToString(m.potentialImplementation)
  let reqSig = formatConceptReq(n, m)

  var relevant: seq[PSym] = @[]
  for cand in candidates:
    if candidateRelevantToImpl(cand, m):
      relevant.add cand

  if relevant.len == 0:
    m.diagnostics[].add "  concept '" & conceptName & "' failed for '" & implName &
      "': no matching '" & reqSig & "'"
  else:
    m.diagnostics[].add "  concept '" & conceptName & "' failed for '" & implName &
      "': unsatisfied requirement '" & reqSig & "'"
    const maxShown = 3
    let limit = min(relevant.len, maxShown)
    for i in 0 ..< limit:
      let cand = relevant[i]
      m.magic = cand.magic
      let reason = diagnoseCandidateFailure(c, cand, n, m)
      m.diagnostics[].add "    candidate '" & formatCandidateSig(cand) & "' failed: " & reason
    if relevant.len > maxShown:
      m.diagnostics[].add "    ... (" & $(relevant.len - maxShown) & " more candidate(s) omitted)"

proc matchSyms(c: PContext, n: PNode; kinds: set[TSymKind]; m: var MatchCon): bool =
  ## Walk the current scope, extract candidates which the same name as 'n[namePos]',
  ## 'n' is the nkProcDef or similar from the concept that we try to match.
  result = false
  let name = n[namePos].sym.name
  var candidates = searchScopes(c, name, kinds)
  searchImportsAll(c, name, kinds, candidates)
  if typeBoundOps in c.features:
    var marker = initIntSet()
    for s in candidates:
      marker.incl(s.id)
    # 1. The concrete type matched against `Self`
    addTypeBoundSyms(c.graph, m.potentialImplementation, name, kinds, marker, candidates)
    # 2. Concrete types already bound in `m.bindings` (e.g. `C = WebBlock`)
    for (_, boundTyp) in pairs(m.bindings):
      if boundTyp != nil and boundTyp.kind != tyVoid:
        addTypeBoundSyms(c.graph, boundTyp, name, kinds, marker, candidates)
    # 2b. Explicit concrete generic arguments on the concept invocation/inst
    if m.invocation != nil and m.invocation.kind in {tyGenericInvocation, tyGenericInst}:
      let lastIdx = m.invocation.kidsLen - ord(m.invocation.kind == tyGenericInst)
      for i in FirstGenericParamAt ..< lastIdx:
        let argTyp = m.invocation[i]
        if argTyp != nil and argTyp.kind != tyVoid:
          addTypeBoundSyms(c.graph, argTyp, name, kinds, marker, candidates)
    # 3. Explicit concrete parameter/return types in the concept signature `n`
    let formalType = defSignatureType(n)
    if formalType != nil:
      for i in 0 ..< formalType.len:
        let paramTyp = formalType[i]
        if paramTyp != nil and paramTyp.kind != tyVoid:
          addTypeBoundSyms(c.graph, paramTyp, name, kinds, marker, candidates)
  for candidate in candidates:
    m.magic = candidate.magic
    if matchSym(c, candidate, n, m):
      result = true
      break
  if not result and m.diagnostics != nil:
    reportConceptMismatch(c, n, candidates, m)

proc conceptMatchNode(c: PContext; n: PNode; m: var MatchCon): bool =
  ## Traverse the concept's AST ('n') and see if every declaration inside 'n'
  ## can be matched with the current scope.
  case n.kind
  of nkStmtList, nkStmtListExpr:
    for i in 0..<n.len:
      if not conceptMatchNode(c, n[i], m):
        return false
    return true
  of nkProcDef, nkFuncDef:
    # procs match any of: proc, template, macro, func, method, converter.
    # The others are more specific.
    # XXX: Enforce .noSideEffect for 'nkFuncDef'? But then what are the use cases...
    const filter = {skProc, skTemplate, skMacro, skFunc, skMethod, skConverter}
    result = matchSyms(c, n, filter, m)
  of nkTemplateDef:
    result = matchSyms(c, n, {skTemplate}, m)
  of nkMacroDef:
    result = matchSyms(c, n, {skMacro}, m)
  of nkConverterDef:
    result = matchSyms(c, n, {skConverter}, m)
  of nkMethodDef:
    result = matchSyms(c, n, {skMethod}, m)
  of nkIteratorDef:
    result = matchSyms(c, n, {skIterator}, m)
  of nkCommentStmt:
    result = true
  else:
    # error was reported earlier.
    result = false

proc resolvedBinding(c: PContext; t: PType; m: MatchCon): PType =
  ## An inferred concept parameter can refer to an implementation-local
  ## generic parameter, for example `Elem[Impl.T]`. Resolve it while the
  ## matcher's private bindings (`Impl.T -> int`) are still available.
  if t.containsUnresolvedType:
    prepareMetatypeForSigmatch(c, m.bindings, m.concpt.sym.info, t)
  else:
    t

proc fixBindings(c: PContext; bindings: var LayeredIdTable; concpt: PType;
                 invocation: PType; m: var MatchCon) =
  # invocation != nil means we have a non-atomic concept:
  if invocation != nil and invocation.kind == tyGenericInvocation:
    assert concpt.sym.typ.kind == tyGenericBody
    
    for i in 0 .. concpt.sym.typ.len - 1:
      let thisSym = concpt.sym.typ[i]
      if lookup(bindings, thisSym) != nil:
        # dont trust the bindings over existing ones
        continue
      let found = m.bindings.lookup(thisSym)
      if found != nil:
        let resolved = resolvedBinding(c, found, m)
        when logBindings: echo "Invocation bind: ", thisSym, " ", resolved
        bindings.put(thisSym, resolved)
    
    # bind even more generic parameters
    let genBody = invocation.base
    assert genBody.kind == tyGenericBody
    for i in FirstGenericParamAt ..< invocation.kidsLen:
      let bpram = genBody[i - 1]
      if lookup(bindings, invocation[i]) != nil:
        # dont trust the bindings over existing ones
        continue
      let boundV = lookup(bindings, bpram)
      when logBindings: echo "generic body bind: '", invocation[i], "' '", boundV, "'"
      if boundV != nil:
        bindings.put(invocation[i], boundV)
  bindings.put(concpt, m.potentialImplementation)

proc fixConstraintBindings(c: PContext; bindings: var LayeredIdTable;
                           invocation: PType; m: MatchCon) =
  ## Propagates only the dependent parameters of a concept constraint. The
  ## concept itself and its private matcher bindings must remain unbound so
  ## that independent constraints using the same concept don't get coupled.
  if invocation != nil and invocation.kind == tyGenericInvocation:
    let genBody = invocation.base
    assert genBody.kind == tyGenericBody
    for i in FirstGenericParamAt ..< invocation.kidsLen:
      if lookup(bindings, invocation[i]) == nil:
        let boundValue = m.bindings.lookup(genBody[i - 1])
        if boundValue != nil:
          bindings.put(invocation[i], resolvedBinding(c, boundValue, m))

proc processConcept(c: PContext; concpt, invocation: PType, bindings: var LayeredIdTable; m: var MatchCon): bool =
  let prevInvocation = m.invocation
  m.invocation = invocation
  m.bindings = m.bindings.newTypeMapLayer()
  if invocation != nil and invocation.kind == tyGenericInst:
    let genericBody = invocation.base
    for i in 1..<invocation.kidsLen-1:
      # instGenericContainer can bind `tyVoid`
      if invocation[i].kind != tyVoid:
        bindParam(c, m, genericBody[i-1], invocation[i])
  result = conceptMatchNode(c, concpt.conceptBody, m)
  if result:
    if mfDontBind notin m.flags:
      fixBindings(c, bindings, concpt, invocation, m)
    elif mfBindGenericParam in m.flags:
      fixConstraintBindings(c, bindings, invocation, m)
  m.invocation = prevInvocation

proc conceptMatch*(c: PContext; concpt, arg: PType; bindings: var LayeredIdTable;
                   invocation: PType, flags: set[MatchFlags] = {};
                   diagnostics: ptr seq[string] = nil): bool =
  ## Entry point from sigmatch. 'concpt' is the concept we try to match (here still a PType but
  ## we extract its AST via 'concpt.n.lastSon'). 'arg' is the type that might fulfill the
  ## concept's requirements. If so, we return true and fill the 'bindings' with pairs of
  ## (typeVar, instance) pairs. ('typeVar' is usually simply written as a generic 'T'.)
  ## 'invocation' can be nil for atomic concepts. For non-atomic concepts, it contains the
  ## `C[S, T]` parent type that we look for. We need this because we need to store bindings
  ## for 'S' and 'T' inside 'bindings' on a successful match. It is very important that
  ## we do not add any bindings at all on an unsuccessful match!
  var m = MatchCon(bindings: bindings, potentialImplementation: arg, concpt: concpt,
                   flags: flags, marker: initHashSet[ConceptTypePair](),
                   diagnostics: diagnostics)
  if arg.isConcept:
    let argSkipped = arg.skipTypes(ignorableForArgType)
    let aInv = if argSkipped.kind in {tyGenericInvocation, tyGenericInst}: argSkipped else: nil
    result = conceptsMatch(c, concpt.reduceToBase, argSkipped.reduceToBase, m, invocation, aInv) >= mkSubset
  elif arg.acceptsAllTypes:
    # XXX: I think this is wrong, or at least partially wrong. Can still test ambiguous types
    result = false
  elif mfCheckGeneric in m.flags:
    # prioritize concepts the least. Specifically if the arg is not a catch all as per above
    result = true
  else:
    result = processConcept(c, concpt, invocation, bindings, m)

  
