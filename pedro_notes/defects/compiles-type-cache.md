# Speculative `compiles(...)` and `probing` type instantiations poison `typeInstCache`

## Symptom and reproducer

When instantiating a generic type fails inside `compiles(...)` (or during `probing` overload resolution), the partially or unsuccessfully instantiated `tyGenericInst` remained in `ModuleGraph.typeInstCache` and `typeInstIndex`.
Subsequent `compiles(...)` checks (or later non-speculative instantiations) hit the cached entry and returned `true` for a type that fails to compile.

```nim
type
  Pair[T] = object
    a: T
    b: typeof((when T is int: {.error: "no int".} else: 1))

static:
  doAssert not compiles((var x: Pair[int]; x))
  doAssert not compiles((var x: Pair[int]; x)) # returned true before this fix
```

## Expected and observed behavior

- **Expected:** Both `compiles((var x: Pair[int]; x))` checks return `false`, nested `compiles(...)` blocks do not corrupt enclosing checks, and failed `probing` instantiations do not pollute `typeInstCache` / `typeInstIndex`.
- **Observed before fix:** `tryExpr` rolled back `procInstCache` via `c.generics` and `removeProcInst`, but left `typeInstCache` and `typeInstIndex` untouched. On the first `compiles((var x: Pair[int]; x))`, `cacheTypeInst` and `indexTypeInst` registered `Pair[int]` before `replaceTypeVarsT` errored on field `b`; the second check hit the cached `Pair[int]` and evaluated to `true`.

## Cause and repair

1. **Bucket removal for type instances (`compiler/modulegraphs.nim`):**
   - Generalized `removeFromBucket` to `[K, V]` returning `bool`, and added `removeTypeInst*(g: ModuleGraph; generic: PSym; inst: PType)` to delete `inst` from `g.typeInstCache[generic.itemId]` and (when `inst.kidsLen > FirstGenericParamAt`) `g.typeInstIndex[(generic.itemId, typeInstHash(inst))]`.
   - `removeTypeInst` is idempotent so early removal on `cl.probing` failures does not fail outer `tryExpr` rollback.
2. **Speculative tracking on `PContext` (`compiler/semdata.nim`, `compiler/semexprs.nim`):**
   - Added `typeInsts*: seq[tuple[genericSym: PSym, inst: PType]]` to `TContext` and recorded `(s, inst)` in `addToGenericCache` whenever `c.compilesContextId > 0`.
   - In `tryExpr` (`compiler/semexprs.nim`), saved/cleared/restored `c.typeInsts` across speculative scopes (supporting nested `compiles(...)`) and walked `c.typeInsts` in reverse inside `clearCompilesInstantiationCache` to invoke `c.graph.removeTypeInst`.
3. **Probing cleanup (`compiler/semtypinst.nim`):**
   - When `cl.probing` returns early on `tyError` in `handleGenericInvocation` (either parameter substitution or body substitution), immediately call `cl.c.graph.removeTypeInst(result[0].sym, result)` if `cached` is true.

## Validation and limits

- Added [`tests/compiles/tcompiles_type_cache.nim`](../../tests/compiles/tcompiles_type_cache.nim) covering repeated `compiles(...)` checks on failing generic types, nested `compiles(...)`, recursive generic types (`RecNode[T]`), and post-index destructor/copy errors inside `compiles(...)`.
- Ran `testament cat compiles` (8/8 passed) and `testament cat concepts` (61 passed, 1 skipped) under `bin/nim-local`.
