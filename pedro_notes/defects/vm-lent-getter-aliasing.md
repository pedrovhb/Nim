# VM `lent` getters on by-value objects alias or dangle into popped frames

## Reproducer

```nim
type Box = object
  a, b: string

proc getA(x: Box): lent string = x.a
proc getB(x: Box): lent string = x.b

proc probe(): (bool, string) =
  let x = Box(a: "alpha", b: "beta")
  let y = Box(a: "gamma", b: "delta")
  let eq = Box(a: "alpha", b: "beta").getA == Box(a: "gamma", b: "delta").getA
  let cat = x.getA & "|" & x.getB & "|" & y.getA & "|" & y.getB
  (eq, cat)

const vmRes = probe()
let rtRes = probe()
doAssert vmRes == rtRes
```

Before this fix, compile-time evaluation returned `(true, "gamma|delta|gamma|delta")`, while runtime C and JS returned `(false, "alpha|beta|gamma|delta")`.
Chained or multi-`lent` accesses on non-copyable structs could also trigger `Error: attempt to access an invalid address` when the borrowed pointer outlived the callee frame.

## Cause and repair

In the C backend (`compiler/ccgutils.nim::isPassByRef`), parameter 0 of a `lent`-returning routine is passed by pointer so the returned borrow points into the caller's storage rather than into the callee's stack frame.
In the VM (`compiler/vmgen.nim::callLayout`), parameter 0 of a non-macro `lent`-returning routine was passed by value when the object was at or below `BoxThreshold` (64 KiB).
Once the getter returned, `opcRet` popped its stack frame, leaving the returned `lent` address pointing at freed VM frame slots that subsequent `getA` / `getB` calls reused and overwrote.

`callLayout` now marks `firstParamByAddr` for parameter 0 of non-macro `lent`-returning routines (excluding `var`, `lent`, `sink`, `openArray`, `varargs`, `typedesc`, `static`, `void`, and `empty` types, matching `isPassByRef` semantics).
`genArgInto` passes the caller's address (`genValueAddr`) into that parameter slot, and `genProc` marks the callee's parameter 0 as `boxed = true` so reads dereference the caller-owned storage instead of aliasing popped frame slots.

## Validation and limits

[`tests/vm/tvm_lent_getters.nim`](../../tests/vm/tvm_lent_getters.nim) exercises `lent` getters on locals, rvalues, chained `lent` structs, non-copyable objects (`=copy` error), indirect `proc` calls, scalars, `ref` receivers, `openArray`, loops, and `> 64 KiB` objects across VM `const`, C (`--mm:arc`, `--mm:orc`), and JS.
All 4 targets of `tests/vm/tvm_lent_getters.nim`, all 15 targets of `cat lent`, and all 166 targets of `cat vm` passed under `bin/nim-local` on Linux x86-64.

Scope note: `nodeToReg` marshaling in `compiler/vm.nim::evalProc` (host NimScript entry points) was not modified.
