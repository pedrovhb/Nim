## Syntactic reasons to keep a compilation in one semantic graph. Inspect
## declarations before any semantic worker can execute compile-time code.
import ../[ast, trees, wordrecg]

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

proc requiresWholeProgram*(n: PNode): bool =
  result = false
  if n == nil: return false
  if n.kind in {nkVarSection, nkLetSection}:
    for decl in n:
      if decl.kind in {nkIdentDefs, nkVarTuple}:
        for i in 0..<decl.len-2:
          if hasCompileTimeStorage(decl[i]): return true
  for i in 0..<n.safeLen:
    if requiresWholeProgram(n[i]): return true
