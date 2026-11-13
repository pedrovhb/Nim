# VM entry cleanup when execution or value conversion raises

## Defect and baseline

The VM entry points in upstream `b27dcb4f70883978e984e427cc24b64eeb7c875f`
(Nim 2.4.2) perform most cleanup only after a successful return. A compiler
diagnostic hook, an unhandled interpreted exception, a bounds diagnostic, a
native callback exception, or a failing value conversion can bypass that tail.
Embedding applications can catch the native exception and attempt another call,
so this is observable beyond a compiler process that exits after its first error.

The retained state includes the VM stack mark, frame-owned boxes, caller-owned
argument/result payloads, macro node handles, the macro nesting counter, and
the active evaluation mode and semantic context. A failed top-level evaluation
also bypasses `interpreterCode`'s diagnostic-count synchronization, which can
cause the next valid interactive chunk to be skipped.

The source boundaries are `nodeToReg`, `execute`, `execProc`, `interpreterCode`,
`evalConstExprAux`, and `evalMacroCall` in `compiler/vm.nim`. Frame allocation and
box ownership are implemented by `pushFrame`, `allocBox`, and `popFrames` in
`compiler/vmmem.nim`; value conversion and payload destruction remain distinct
operations.

## Correction and ownership

Each entry installs cleanup as soon as it acquires the corresponding state.
Deferred cleanup runs for normal returns, early returns, and escaping native
exceptions. Its ordering matters:

1. Destroy the caller-owned argument/result payloads and release macro input and
   result handles while the registers and any boxes are still accessible.
2. Restore the stack mark captured before the entry's frame was allocated. This
   frees the boxes belonging to that entry and any interrupted nested frames.
3. Restore the previous evaluation context and counters.

`execProc` knows the declared result and parameter types and can use the existing
`destroyReg` ownership rule. Frames and boxes are zero-initialized, so the same
cleanup can inspect arguments whose conversion never started or stopped partway
through. For boxed values, `nodeToReg` must publish the zeroed box address in the
destination register **before** filling it: otherwise a string stored in an early
field becomes unreachable to cleanup when conversion of a later field raises.

The regression uses `array[4097, string]` to exercise that path. Its 65,552-byte
value exceeds `vmlayout.BoxThreshold`, which is 64 KiB in this implementation.
Small tuples and `array[32, string]` remain inline and do not reproduce the boxed
conversion defect. A separate managed-result case fills the first string in the
same large array and then invokes a failing native callback; this verifies result
payload cleanup as well as box release.

Macro cleanup releases the initialized result handle and formal/generic input
handles, restores the previous call site, template-instantiation counter pointer,
source heuristic, evaluation mode, and semantic context, and decrements the macro
nesting counter even after generation or execution fails. A successfully returned
`PNode` retains its normal native reference after its VM handle is released.

For constant/static evaluation, the existing restoration of `locals` immediately
after code generation remains in place. The new deferred restoration also covers
generation errors and empty-code early returns. It does not leave the temporary
local set active during execution.

For callback reentry, the saved mark belongs to the inner invocation. Popping to
that mark preserves the still-active outer frame. This change does not reset the
whole allocator or discard the caller's live arguments.

## Regression coverage

`tests/compilerapi/tvmexecutionunwind.nim` builds its own lower-level host and
loads the fixture source from a string; it does not depend on the external runtime
lab. The test uses a throwing compiler diagnostic hook and runs three rounds in
the same VM. It checks:

- Exact stack-mark restoration after script raises, bounds failures, native
  callback failures, failed argument conversion, and cyclic-result conversion.
- Exact heap-counter equality for caller-owned strings, partially initialized
  boxed arguments, and managed boxed results interrupted by a native callback.
- Release of a large primitive result box after an interpreted exception.
- A nested failing invocation caught by a native callback while the outer call
  retains its frame and returns the expected result.
- Preservation of native callback state and subsequent successful VM calls.
- Static/constant evaluation mode and semantic-context restoration, including an
  empty-code early return.
- Macro node-handle balance, nesting counter, mode, and the enclosing call site.
- A failed top-level evaluation followed immediately by a valid chunk, proving
  that the diagnostic-count update occurs on failure.

The exact heap checks use 65,527-character strings: the eight-byte payload header
and terminating byte make the total exactly 65,536 bytes. This avoids depending
on the separate large-allocation accounting correction. Script exceptions are
allowed a small residual allocation because exception-reference ownership is an
existing, separate defect; the assertion still rules out retaining the large
caller argument or result box.

The test declares both `--mm:orc` and `--mm:refc` in its Testament matrix. Both
configurations passed on 13 November 2026 with `VM entry cleanup passed` after
three rounds. The boxed partial-argument addition first failed the exact heap
assertion with the earlier cleanup patch; publishing the box before conversion
made it pass. Direct commands from this checkout are:

```sh
bin/nim-upstream c -r --skipUserCfg:on --mm:orc -d:release --hints:off \
  --nimcache:build/unwind-regression/orc \
  --out:build/unwind-regression/tvmexecutionunwind-orc \
  tests/compilerapi/tvmexecutionunwind.nim

bin/nim-upstream c -r --skipUserCfg:on --mm:refc -d:release --hints:off \
  --nimcache:build/unwind-regression/refc \
  --out:build/unwind-regression/tvmexecutionunwind-refc \
  tests/compilerapi/tvmexecutionunwind.nim
```

`bin/nim-upstream` is the locally preserved pristine upstream compiler; these
commands compile the current compiler modules into the test host. They do not
replace the bootstrap compiler. The integrated fork compiler and broader
compilerapi/macro/VM regression results are recorded in the fork's validation
notes.

## Measured boundaries and remaining defects

The accompanying `vm-execution-unwind.json` records the compact before/after
runtime probe. The baseline uses upstream `vm.nim`; the candidate uses this entry
cleanup and the separately committed allocator-accounting correction. The probe
passes a 65,536-character string and repeats its cases twice. Raw counter deltas
are preserved rather than silently normalized: the baseline allocator accounts
for the requested size when allocating a large block but its aligned capacity
when freeing it. A fully freed such string formerly produced a -7-byte delta.
The aligned regression above checks ownership independently of that issue.

The two-round probe ended with 944 used stack bytes, four live node handles, and
a macro nesting count of two before the fix. After the fix those values were
all zero. A failing inner call restored its enclosing stack mark from 80 bytes
back to 80 bytes; the outer call still returned 131,079. Bounds failure, native
callback failure with a caller-supplied string, and rejection of a later argument
all had zero candidate heap delta. An interpreted exception still added 112
bytes, the interrupted local string retained 65,552 bytes, and the rejected
cyclic reference retained 16 bytes in these fixtures.

This repair provides structural unwind and the cleanup supported by the existing
caller-owned value contract. It is **not complete transaction rollback or complete
managed-memory recovery after every failed execution**:

- An arbitrary interrupted VM local has no complete type/liveness map available
  at this entry boundary. A native callback failure after allocating a local
  string can leave that string's heap payload allocated even though the frame
  and its boxes are popped. Running every possible destructor would be unsafe
  for moved, borrowed, or uninitialized registers.
- `destroyReg`/`destroyValue` currently release string, sequence, aggregate, and
  NimNode payloads according to their existing rules; they do not implement full
  ownership cleanup for refs and closures. Raised exception objects remain
  retained, and `currentExceptionA` can remain populated. Cyclic reference
  results also remain retained when conversion rejects the cycle.
- Global writes, native callback side effects, compiler caches, and semantic
  declarations made before failure are not rolled back. A damaged semantic
  session should still be discarded by the host rather than treated as a
  transaction that failed without effects.
- Same-context callback reentry still resets the loop/call-depth budgets through
  the existing `execProc` entry behavior. Fixing that budget policy is a separate
  change; this patch makes no sandboxing or resource-isolation claim.
- Raw pointers into a popped frame or box are invalid. A host must copy a value
  or keep its own explicit resource handle instead of retaining those addresses.

The separate interpreter-disposal fix reclaims all VM-owned regions when the
host is finished with an instance, including payloads left by the unresolved
paths above. It does not execute the skipped interpreted destructor hooks or
undo host effects.
