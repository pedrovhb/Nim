# Declaration concepts ignore `of A, B` inheritance and crash on doc comments

## Symptom and reproducer

New-style declaration concepts (`nkTypeClassTy` with `n[0].kind == nkEmpty`) suffered from three related declaration-checking defects:

1. **`of A, B` inheritance was ignored:** `semTypeClass` never semanticized `n[2]` (`nkOfInherit`) for `tyConcept`, and `semConceptDecl` failed with `unexpected construct in the new-styled concept: <empty>` when `concept of A, B` had no body (`n[3].kind == nkEmpty`).
2. **Doc comments poisoned `conceptBody`:** `semConceptDecl` kept `nkCommentStmt` nodes inside `conceptBody`. During concept-to-concept matching (`Derived is Base`), `cmpConceptDefs` checked `fn.kind == an.kind` on two `nkCommentStmt` nodes and crashed reading `fn[namePos].sym.name`.
3. **`Self` preservation during generic parent substitution:** instantiating generic parent concept signatures via `replaceTypeVarsT` stripped `tfPacked` from `Self` (`tyTypeDesc`), breaking `isSelf` recognition.

```nim
type
  HasId = concept
    ## Doc comment inside concept body
    proc id(x: Self): int

  HasName = concept
    proc name(x: Self): string

  Combined = concept of HasId, HasName
  CombinedDoc = concept of HasId, HasName
    ## Doc-only body

static:
  doAssert Combined is HasId
  doAssert CombinedDoc is Combined
```

## Expected and observed behavior

- **Expected:** `concept of A, B` (with empty body, doc-only body, or additional requirements; across concrete, generic, diamond, and forward-ordered concepts) flattens inherited routine requirements into `conceptBody`, strips `nkCommentStmt`/`nkEmpty`, preserves `Self`, rejects non-new-style parents / uninstantiated generics / inheritance cycles cleanly, and ranks derived concepts above base concepts in overload resolution (`sumGeneric`).
- **Observed before fix:** `Combined = concept of HasId, HasName` errored with `unexpected construct in the new-styled concept: <empty>`, `Derived = concept of Base` with a non-empty body silently dropped `Base`'s requirements, and `Combined is HasId` crashed when both bodies contained `##` doc comments.

## Cause and repair

1. **Preserve `Self` during type substitution (`compiler/semtypinst.nim`):**
   - In `replaceTypeVarsTAux` (`of tyTypeDesc:`), returned `t` immediately when `t.isSelf` so `tfPacked` is never stripped when substituting generic parameters in parent concept signatures.
2. **Resolve `nkOfInherit` and forward concept parents (`compiler/semtypes.nim`):**
   - In `semTypeClass` (`isNewStyleConcept(n)`), resolved parent nodes in `n[2]` via `semTypeNode(c, pnode, nil)` (reusing already-resolved `.typ` on `forwardTypeUpdates` re-runs), passed `parentTypes`, `parentNodes`, and `needsForwardUpdate` to `semConceptDeclaration`, and queued `(owner, result, result.n)` on `c.forwardTypeUpdates` when any parent is still `tyForward`.
3. **Flatten inheritance and normalize `conceptBody` (`compiler/concepts.nim`):**
   - Added `collectParentDefs` and `substConceptDef` (`allowMetaTypes = true`) to recursively flatten parent new-style concepts (including generic specializations like `Source[int]`, forwarded generic params `Source[U]`, diamond DAG deduplication via `sameConceptDef`, and forward-ordered ancestors in `baseConcept.n[2]`), while reporting clean `localError` diagnostics for non-concepts, old-style expression concepts, uninstantiated generic concepts, and inheritance cycles.
   - Added `collectOwnConceptDefs` to normalize `result[^1]` (`conceptBody`) to a flat `nkStmtList` (`nfSem`) containing only routine definitions (`nkProcDef..nkIteratorDef, nkFuncDef`), stripping `nkCommentStmt` and `nkEmpty`, and rejecting empty non-inheriting concepts (`n[2].kind == nkEmpty` with 0 routines).
   - Fixed `conceptsMatch` loop hygiene by resetting `var match = false` per `fdef` iteration.

## Validation

- Added `tests/concepts/tconcept_decl_inherit_doc.nim` covering doc comments, single/multiple inheritance, empty and doc-only inherited bodies, overload specificity, diamond inheritance with `Self`, generic parent concepts (`Source[int]`, `Channel[U]`, `SeqSource[B]`), forward-ordered multi-level concepts, and invalid inheritance/empty-body rejection (`c` and `js` targets).
- Verified `tconcept_decl_inherit_doc.nim` (`c`, `js`) and `testament --nim:/tmp/Nim/bin/nim-local cat concepts` (63 passed, 1 skipped `tswizzle.nim`).

## Remaining limits

- New-style concepts inherit only from other new-style concepts (`tyConcept`); inheriting from old-style expression concepts (`tyUserTypeClass`) is explicitly rejected.
- Forward-ordered generic-on-generic concept inheritance inside the same `type` section (`type D[T] = concept of B[T]; B[T] = concept ...`) remains subject to `semGeneric`'s general out-of-scope parameter handling for forward `tyGenericInvocation` ASTs.
