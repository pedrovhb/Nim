# RFC W-2: Unwind-Aware Linear Cleanup, Non-Raising `try...except` DFA, and Earlier-Consumption Diagnostics

## Motivation

Linear resources (`RngKey`, `IrBuilder`, `EventToken`) in `nimjax` and similar numerical/FFI libraries hit three recurring ergonomics issues under ARC/ORC (`--exceptions:goto`):

1. **Defect masking during stack unwinding:** Runtime-checked linear types raise a leak `Defect` inside `=destroy` if not consumed. When a `doAssert` (or another `Defect`) fires before a live `RngKey` is consumed, stack unwinding runs `=destroy(key)`, whose `RngKeyLeakDefect` masks the root `AssertionDefect`.
2. **Spurious `try ... except` move rejection on `{.raises: [].}` discharge calls:** `compiler/dfa.nim` conservatively forked every call inside `try:` into `except:` (via `canRaiseConservative`) and fell through from the normal end of `try:` directly into `except:` branches. Consequently, discharging a non-copyable resource with a `{.raises: [].}` proc after a raising call inside `try:` and again inside `except ValueError:` failed with `'=dup' is not available`.
3. **Missing earlier-consumption context on repeated linear reads:** When a non-copyable variable was explicitly moved (`move(x)` / `wasMoved(x)`) or had already failed an earlier copy/dup check, subsequent `=copy`/`=dup` diagnostics did not report the earlier consuming site.

## Design

### 1. `system.isUnwinding()` and `system.isUnwindingDefect()`
- Added zero-happy-path-overhead thread-local unwind state (`nimUnwindExc` in `lib/system/excpt.nim`), set in `raiseExceptionAux` alongside `pushCurrentException` and cleared on `except` entry (`nimClearUnwindExc()` in `compiler/ccgstmts.nim` for goto, setjmp, and C++ exception modes) and `popCurrentException`.
- Exposed `isUnwinding*(): bool` and `isUnwindingDefect*(): bool` in `lib/system.nim` (plus `nimscript` and `lib/system/jssys.nim` stubs), marked `{.inline, gcsafe, noSideEffect, raises: [].}` so they work in `func` and `=destroy` hooks, including inside raising `finally` blocks where `--exceptions:goto` temporarily saves/clears `*nimErr_`.

```nim
proc `=destroy`(k: RngKey) {.raises: [].} =
  if k.alive and not isUnwindingDefect():
    raise newException(RngKeyLeakDefect, "RngKey was not consumed")
```

### 2. Non-Raising `try ... except` Control Flow in `compiler/dfa.nim`
- Added `exceptCatchesDefect(n: PNode)` and `Con.inDefectTry`.
- When no enclosing `try` explicitly names `Defect` (or a subtype) or root `Exception`:
  - `genCall` uses `canRaise(n[0])` instead of `canRaiseConservative(n[0])`, so `{.raises: [].}` discharge calls do not spuriously fork to `except`.
  - `genTry` emits a `goto` skipping `except` branches on normal completion of the `try:` body (jumping directly to `finally:` or past `try`).
- Explicit `except Defect:` / `except Exception:` handlers and `try ... finally` retain full conservative edges.

### 3. Earlier-Consumption Site in `=copy`/`=dup` Diagnostics (`compiler/injectdestructors.nim`)
- Added `Con.consumedAt: Table[int, TLineInfo]`, populated on `genWasMoved`, explicit `mMove`/`mWasMoved`, and `=copy`/`=dup` error sites, and cleared upon full local reassignment (`nkAsgn`/`nkFastAsgn`/`nkSinkAsgn`).
- Preserves existing diagnostic text verbatim when no earlier consumption occurred; appends `; earlier consuming read was here: <file>(<line>, <col>)` (or `; requires a copy because '<x>' was already consumed here: ...`) when an earlier consuming read exists.

## Verification
- `tests/arc/tlinear_unwind_dfa.nim` (ORC & ARC)
- `tests/arc/tlinear_earlier_consume_err.nim` (ORC & ARC)
- Full `testament --nim:bin/nim_dev --targets:c cat destructor` (146 PASS, 0 FAIL) and `cat arc` (188 PASS, 0 FAIL), skipping valgrind-only tests unavailable in the container.
