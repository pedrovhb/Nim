## Syntactic reasons to keep a compilation in one semantic graph. Inspect
## declarations before any semantic worker can execute compile-time code.
import ../[ast, trees, wordrecg, options, idents]

type CondVal* = enum
  ## Only a definite false condition can remove a branch from a static scan.
  cvFalse, cvTrue, cvUnknown

proc toCondVal*(b: bool): CondVal = (if b: cvTrue else: cvFalse)

proc condNot*(a: CondVal): CondVal =
  case a
  of cvFalse: cvTrue
  of cvTrue: cvFalse
  of cvUnknown: cvUnknown

proc condAnd*(a, b: CondVal): CondVal =
  if a == cvFalse or b == cvFalse: cvFalse
  elif a == cvTrue and b == cvTrue: cvTrue
  else: cvUnknown

proc condOr*(a, b: CondVal): CondVal =
  if a == cvTrue or b == cvTrue: cvTrue
  elif a == cvFalse and b == cvFalse: cvFalse
  else: cvUnknown

proc guard(conf: ConfigRef; n: PNode): CondVal =
  # Do not evaluate user code in the preflight. Unknown guards keep all
  # possibly selected alternatives, including an `else` after an unknown.
  if n.kind == nkPar and n.len == 1: return guard(conf, n[0])
  if n.safeLen >= 2 and n[0].kind == nkIdent:
    let op = n[0].ident.s
    if n.kind == nkCall and op == "defined" and n.len == 2 and n[1].kind == nkIdent:
      return toCondVal(isDefined(conf, n[1].ident.s))
    if n.kind == nkPrefix and op == "not": return condNot(guard(conf, n[1]))
    if n.kind == nkInfix and n.len == 3:
      case op
      of "and": return condAnd(guard(conf, n[1]), guard(conf, n[2]))
      of "or": return condOr(guard(conf, n[1]), guard(conf, n[2]))
      else: discard
  cvUnknown

proc hasCompileTimeStorage(name: PNode): bool =
  result = false
  if name.kind != nkPragmaExpr or name.len != 2: return false
  for pragma in name[1]:
    case whichPragma(pragma)
    of wCompileTime: result = true
    of wMagic:
      # system/compilation.nim declares nimvm as a magic compile-time let.
      # It has no mutable storage or initialization to replay.
      if pragma.safeLen == 2 and pragma[1].kind == nkStrLit and
          pragma[1].strVal == "Nimvm": return false
    else: discard

proc requiresWholeProgram*(conf: ConfigRef; n: PNode): bool =
  result = false
  if n == nil: return false
  # An importer needs the producer's unnamed rewrite registrations, which
  # are absent from the NIF replay log.
  if n.kind in {nkMacroDef, nkTemplateDef} and n.len > patternPos and
      n[patternPos].kind != nkEmpty: return true
  if n.kind == nkWhenStmt:
    for branch in n:
      if branch.kind in {nkElifBranch, nkElifExpr} and branch.len == 2:
        if requiresWholeProgram(conf, branch[0]): return true
        let active = guard(conf, branch[0])
        if active != cvFalse and requiresWholeProgram(conf, branch[1]): return true
        if active == cvTrue: break
      elif requiresWholeProgram(conf, branch): return true
    return false
  if n.kind in {nkVarSection, nkLetSection}:
    for decl in n:
      if decl.kind in {nkIdentDefs, nkVarTuple}:
        for i in 0..<decl.len-2:
          if hasCompileTimeStorage(decl[i]): return true
  for i in 0..<n.safeLen:
    if requiresWholeProgram(conf, n[i]): return true
