# `fixupCall` emits `genAssignment` before `raiseExit` on hidden-`Result` calls

## Symptom and reproducer

When a procedure returning a hidden-`Result` type (`isInvalidReturnType(p.config, typ)`, such as an `object of RootObj` or fixed-size `array`) is called via the `preventNrvo` temporary path in `fixupCall` and raises before assigning `result`, the caller's generated C executes `genAssignment(p, d, tmp, {})` before checking `if (NIM_UNLIKELY((*nimErr_))) goto BeforeRet_;`.

```nim
type
  Base = object of RootObj
    x: int
  Sub = object of Base
    y: int

proc copyBase(b: Base): Base {.noinline.} =
  result = b

proc trigger(b: Base): int {.noinline.} =
  let c = copyBase(b)
  c.x

var s = Sub(x: 1, y: 2)
try:
  discard trigger(s)
except ObjectAssignmentDefect:
  echo "caught"
```

## Expected and observed behavior

- **Expected:** `copyBase` raises `ObjectAssignmentDefect` (or any exception) before writing `*Result`, `trigger` checks `*nimErr_` immediately after the call, and unwinds without reading or copying the uninitialized temporary `T1_`. Similarly, for an aliased raising call returning a hidden-`Result` array (`a = raisingArr(a)`), `a` retains its pre-call value inside the `except` handler.
- **Observed before fix (at `42472319dd13b291f528602120138d1be8a8b85b` / staged `09c9ccd90294deab2576c031ed437c640faf3483`):** Under `--mm:orc` and `--mm:arc` (default `--exceptions:goto`), `trigger(s)` executes `isObjAsgnSlicing(T1_.Sup.m_type, ...)` on uninitialized stack memory before checking `*nimErr_` and crashes with `SIGSEGV` (exit code `139`). In the `array[4, int]` aliased reproducer (`a = raisingArr(a)`), `a` is overwritten from `[1, 2, 3, 4]` to `[0, 0, 0, 0]` before unwinding to `except ValueError`.

## Cause

In `compiler/ccgcalls.nim` (`fixupCall`), the `isInvalidReturnType` branch placed `flushStrSyncs(p, mark)` and `if canRaise: raiseExit(p)` *after* the `if d.k in {locTemp, locNone} or not preventNrvo(...)` conditional. Consequently, the `else` branch emitted:

1. `call(..., &tmp)` (which leaves `tmp` uninitialized when the callee raises before writing `*Result`, because `getResultTemp` delegates initialization to the callee and `genProcAux` skips `resetLoc` when `allPathsAsgnResult == InitSkippable` and the type has no destructor),
2. `genAssignment(p, d, tmp, {})` (which runs `genObjAsgnCheck` / `isObjAsgnSlicing(tmp.Sup.m_type, ...)` and copies `tmp` into `d`),
3. `flushStrSyncs(p, mark)`,
4. `if canRaise: raiseExit(p)`.

Both sibling paths in the same file (`genClosureCall` and the non-`isInvalidReturnType` `else` branch in `fixupCall`) already emit `flushStrSyncs(p, mark)` and `if canRaise: raiseExit(p)` before `genAssignment(p, d, tmp, {})`.

## Repair

Move `flushStrSyncs(p, mark)` and `if canRaise: raiseExit(p)` into both arms of `if d.k in {locTemp, locNone} or not preventNrvo(p, d.lode, le, ri):` inside `fixupCall` so they execute immediately after the call and strictly before `genAssignment(p, d, tmp, {})` in the temporary-return arm.

## Validation

- Self-hosted 3-stage release bootstrap (`./koch boot -d:release --skipUserCfg --skipParentCfg --hints:off`): `executables are equal: SUCCESS!`.
- Focused regression test `tests/arc/thidden_result_raise_order.nim` (`--mm:orc`, `--mm:arc`, `--mm:orc --exceptions:setjmp`, `--mm:arc --exceptions:setjmp`): 4/4 PASS.
- Testament C/C++ categories (`--valgrind:off --targets:"c cpp"`):
  - `destructor`: 157/157 PASS (0 fail, 10 JS skipped)
  - `objects`: 57/57 PASS (0 fail, 3 skipped)
  - `arc`: 212/213 PASS (3 JS skipped; 1 env failure `tasyncorc.nim` due to `OSError: Address already in use` in container)
  - `exception`: 64/65 PASS (4 skipped; 1 env failure `t13115.nim` shelling out to `nim r -b:js` without `nodejs`)
  - `errmsgs`: 175/176 PASS (1 pre-existing baseline failure `tuntypedoverload.nim`, verified identically failing on unpatched `09c9ccd`)

## Remaining limitations

- This change does not alter `preventNrvo` / `aliases.nim` (`skLet` aliasing heuristic), which is a separate NRVO optimization concern; real aliasing cases (`b = raisingBase(b)`, `a = raisingArr(a)`) inherently require the temporary path and now preserve unwind ordering.
