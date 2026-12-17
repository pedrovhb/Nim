# Nested `compiles` can reuse a failed generic procedure

## Reproducer

```nim
proc broken[T](x: T) = x.noSuchMethod()

static:
  doAssert not compiles(broken(1))
  doAssert not compiles(block:
    when compiles(broken(1)):
      discard
    broken(1))
```

Both checks should reject `broken(1)` because `int` has no `noSuchMethod`.
The first assertion passes, but the second fails on the upstream Linux x86-64 Nim 2.4.5 nightly `5b1a7da42` and the uncorrected fork merge `e5862af5d`.
The merge compiler was built before committing the merge and reports its first parent `3bd70d8cb`.
The earlier fork compiler `7ace25d32` also accepts the invalid block.

## Cause and repair

`generateInstance` in `compiler/seminst.nim` caches a new procedure before checking its body so that recursive calls can resolve it.
Nested `tryExpr` calls share a `compilesContextId` to allow recursion into the enclosing instance.
Each call records its own additions in `c.generics`.

Upstream `d1c4d0a69` removed those additions from `procInstCache` on return from `tryExpr`.
Upstream `a8a4f585a` moved lookups to `procInstIndex` and `procBindingIndex`, but cleanup still touched only the original table.
The inner check left the failed instance available to the outer check under the same context ID.
A cache hit skipped the body error.

`ModuleGraph.removeProcInst` now mirrors `addProcInst` for the primary cache, concrete-type index and, for nonempty binding snapshots, binding index.
Cleanup walks additions in reverse order and removes the exact instance by reference, preserving other instances in the same bucket.
It deletes empty buckets.

## Validation and limits

[`tests/compiles/tnested_generic_cache.nim`](../../tests/compiles/tnested_generic_cache.nim) reproduces the false positive and checks that a recursive call can still use an enclosing instance whose object argument hashes to the same bucket.
The uncorrected nightly and merge failed the final assertion.
An assertions-enabled ORC compiler built from the corrected merge passed `nim c`, `nim check` and `nim js` on this test.

A separate `nimeval` probe evaluated two failed `broken(1)` checks around a successful `compiles(good(1))`, then called `good("kept")` outside `compiles`, where `proc good[T](x: T) = discard`.
Inspecting the entries for each generic after `evalScript` gave these context IDs.
ID `0` denotes a permanent instance.

| Source | Generic | `procInstCache` | `procInstIndex` | `procBindingIndex` |
| --- | --- | --- | --- | --- |
| Upstream `5b1a7da42` | `broken` | empty | 1, 3 | 1, 3 |
| Upstream `5b1a7da42` | `good` | 0 | 0, 2 | 0, 2 |
| Corrected fork | `broken` | empty | empty | empty |
| Corrected fork | `good` | 0 | 0 | 0 |

This checks procedure cache membership.
It does not measure total compiler memory or change generic type caching.
