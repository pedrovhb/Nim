# Pending `sink` arguments and sink-passed constructors leak on later argument raise

## Symptom and reproducer

When a call passes an owned value into a `sink` parameter (or constructs a composite passed to a `sink` parameter or `ref` constructor) and a subsequent argument, field, or element raises an exception before the call or constructor completes, the already-evaluated `sink` value was never registered with a scope cleanup and leaked at runtime.
For linear types (`=destroy` `{.error.}`), temporary sink arguments (`take(LinearTicket(), risky(cond))`) escaped leak checking altogether, while named locals (`take(l, risky(cond))` and `take(Wrap(t: t), risky(cond))`) were diagnosed on the moved-from local via the `pendingSink` heuristic in `compiler/optimizer.nim` rather than on the staged call-site temporary.

```nim
type Payload = object
  id: int
  counter: ptr int

proc `=destroy`(p: var Payload) =
  if p.id != 0 and p.counter != nil: inc p.counter[]

proc makePayload(id: int, c: ptr int): Payload {.raises: [].} =
  Payload(id: id, counter: c)
proc boom(): int = raise newException(ValueError, "boom")
proc take(p: sink Payload, x: int) = discard

var destroyed = 0
try:
  take(makePayload(1, addr destroyed), boom())
except ValueError:
  discard
doAssert destroyed == 1 # failed with 0 before this fix
```

## Expected and observed behavior

- **Expected:** Any `sink` argument (and any earlier owned field of a `sink`-passed or `ref` constructor) that finishes evaluation before a later raising expression is staged into an exception-guarded temporary (`=destroy` registered in the enclosing scope `final` list with `needsTry = true`) and moved into the call only after all raising expressions up to `lastRaising` have succeeded.
- **Observed before fix:** `makePayload(1, addr destroyed)` lived only on the evaluation stack or in an unregistered temp when `boom()` raised, leaving `destroyed == 0`. For `Pair(a: makePayload(...), b: boomP())`, `[makePayload(...), boomP()]`, `(makePayload(...), boomP())`, and `RefPair(a: makePayload(...), b: boomP())`, `p(..., mode = sinkArg)` bypassed `genSink`'s `stageFields` path.

## Cause and repair

1. **Call-site `sink` argument staging (`compiler/injectdestructors.nim`):**
   - In `nkCallKinds`, scan arguments `1..<args` for the last position `lastRaising` where an earlier owning `sink` argument (`hasDestructor(c, arg.typ)`, excluding `tyOpenArray`/`tyVarargs` and `nil` literals) precedes a raising expression (`canInterruptConstructor(arg)`). Unlike `needsFieldCleanup`, `isInertValue` is not skipped for `ownsSink` because call arguments are evaluated strictly left-to-right before the call executes.
   - If `lastRaising > 0`, stage non-symbol callee expressions first, then stage `1..lastRaising` in evaluation order:
     - Owned `sink` arguments are bound via `nkFastAsgn` to an initialized temporary (`sfVolatile` under `excSetjmp`) protected by `addLocalDestroy` (`s.needsTry = true`) and moved into the call with `destructiveMoveVar` only after `lastRaising` succeeds.
     - Non-sink intermediate value arguments are preserved in evaluation order via `stageValue` (plain scalars/PODs), `ensureDestruction` temp extraction (for `nkStmtListExpr` ending in `skTemp`), or an owning `=copy` + `addLocalDestroy` copy (`genCopy`/`finishCopy`) when `hasDestructor` is true on a non-delayable lvalue so later mutating arguments cannot cause use-after-free.
     - Non-sink `tyVar`/`tyLent`/`tyOpenArray`/`tyVarargs` arguments are decomposed by `stageNonValueArg` (`nkHiddenAddr`, `nkBracketExpr`, `nkDotExpr`, `nkCheckedFieldExpr`, `nkDerefExpr`, `nkBracket`, `nkConv`, `mSlice`, and `tyVar`-returning calls via `nkAddr(nkHiddenDeref(arg))` + `nkHiddenAddr(nkDerefExpr(tmpPtr))`).
2. **Constructor staging in `sinkArg`/`consumed`/`ref` modes (`compiler/injectdestructors.nim`):**
   - Added `directSink` parameter to `p(...)` (set only by `moveOrCopy`'s direct `genSink` targets and forwarded to `mArrToSeq` arg 1 so `genSink`'s zero-copy `inPlace` / `seqLiteral` / `stageFields` fast paths remain intact).
   - Non-`directSink` `nkBracket`/`nkTupleConstr` (non-`openArray`/`varargs`) and `nkObjConstr` (`isRefConstr` or `mode != normal and not directSink`) with `needsFieldCleanup` now stage their fields through `stageConstr` (`stageFields` + `constrTmp` + `wasMoved`). For `ref` constructors with interrupting fields (`mayInterrupt`), `refField` optimization is disabled so `afterConstr` does not double-move staged temporaries.
3. **Removal of `pendingSink` workaround (`compiler/optimizer.nim`):**
   - Removed `owns` and the `pendingSink` branch in `track`: because pending `sink` arguments are now staged into scope-guarded temporaries before the raising argument runs, linear leak checks (`findLeak`) move the original variable cleanly and diagnose the actual staged call-site temporary instead.

## Validation and limits

- Updated expected diagnostic locations/types in `tests/destructor/tlinear_leaks.nim` (`laterArgument`) and `tests/destructor/tlinear_composite_leaks.nim` (`pendingWrap`, `pendingResult`) to reflect the staged call-site temporary (`<LinearTicket>` / `<Wrap>`).
- Added [`tests/destructor/tsink_arg_unwind.nim`](../../tests/destructor/tsink_arg_unwind.nim) (8 matrix targets across C ARC/ORC, `goto`/`setjmp`, `-d:useMalloc`, JS, plus compile-time VM `static:`) and [`tests/destructor/tlinear_temp_sink_leaks.nim`](../../tests/destructor/tlinear_temp_sink_leaks.nim) (`c` and `check`).
- Ran `testament --valgrind:off cat destructor` (all tests passed) and `testament --valgrind:off cat arc` (211/212 passed; `tests/arc/tasyncorc.nim` failed at runtime with `Address already in use` in `asynchttpserver.bindAddr`, an environment port collision unrelated to this change).

Scope note: `spawn` expressions (`inSpawn > 0`), magic calls `{mEnsureMove, mNew, mNewFinalize, mAnd, mOr}`, and `tyOpenArray`/`tyVarargs` sink parameters are not staged by the call-site pass.
