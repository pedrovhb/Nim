# Independent review of VM entry cleanup

Reviewed on 2026-11-13. The review covered `compiler/vm.nim` entry boundaries,
`vmmem` frame/handle ownership, `vmvalue` conversion, and `vmlayout` storage.
The focused regression author subsequently corrected the one gap identified
below. No remaining blocker was found within the documented entry-cleanup
scope.

## Ownership and control flow checked

- `rawExecute` returns the root frame pointer from the root routine's `opcRet`.
  Therefore `execProc` can release its caller-owned result through `tos.fp`
  on both normal and exceptional paths. Result/argument cleanup is deferred
  after frame-pop cleanup is registered, so it executes first while storage
  remains accessible.
- `pushFrame` and `allocBox` create zeroed memory. Macro cleanup can therefore
  inspect not-yet-initialized argument and result slots. `decNodeRef` ignores
  handle zero. Formal/generic inputs use the same release rules as their
  successful setup path; static parameters use their underlying value type.
- A returned macro `PNode` is retained by the native function result before
  its VM handle is released. The cleanup restores prior call-site/context
  state instead of assuming no enclosing evaluation exists.
- Static evaluation restores `locals`, evaluation mode and semantic context
  after errors and empty-code returns. Macro nesting accounting is balanced
  even when generation fails before execution. `interpreterCode` synchronizes
  diagnostic counts when execution raises.
- Nested callback reentry pops to the inner invocation's saved mark. The
  outer frame and its existing boxes remain below that mark.

## Finding corrected during review

The initial `nodeToReg` implementation allocated a large value's box, filled
it with `storeValue`, and only then published the box address in its register.
If conversion allocated an early string payload and then rejected a later
element, deferred cleanup saw register zero and could not reach that payload.
Popping the frame freed the box alone.

The corrected ordering stores the zeroed box address **before** conversion.
This makes partial initialization reachable through the same typed cleanup.
The regression author confirmed the failure before that adjustment and the
successful result afterward under both ORC and refc.

This review also corrected a test-size assumption: `BoxThreshold` is **64 KiB**,
with a strict greater-than comparison. Two-string tuples and arrays of 32
strings are inline. The strengthened regression uses `array[4097, string]`
for partial argument conversion and a managed result interrupted by a native
callback, plus `array[8193, int]` for a primitive boxed result.

## Evidence and limits

The author-run focused regression passed ORC and refc, three rounds per host,
after the publication-order correction; see the
[entry-cleanup defect note](../../defects/vm-execution-unwind.md).
This lane's earlier category run passed all **7 compiler API checks**,
**26 statictypes**, **56 concepts**, **118 macros** and **147 VM checks**,
with two declared skips. Those category results precede the strengthened
boxed-value case and do not substitute for its focused verification.

The patch deliberately does not claim complete managed-memory recovery.
`destroyReg`/`destroyValue` cover their existing string, sequence, aggregate
and NimNode rules; refs, closures, retained exceptions and interrupted
VM-owned locals still have separate ownership gaps. The loop/call-depth
budget behavior of callback reentry remains separate. Side effects and
semantic declarations made before failure are not rolled back.

The exact heap-balance regression uses a payload whose header, bytes and
terminator total 65,536 bytes, so it stands independently of the separately
identified allocator-accounting correction.
