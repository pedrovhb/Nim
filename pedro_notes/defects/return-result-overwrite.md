# An explicit return overwrites an owned result without releasing it

## Symptom and cause

With ARC or ORC, a procedure that assigns owned storage to `result` and later
returns a different expression can permanently lose the original allocation:

```nim
proc replace(): ref Payload =
  result = new Payload
  return nil
```

`return expr` has assignment semantics: the old result must remain available
while `expr` is evaluated, then its ownership must be released when the new
value replaces it. In `compiler/injectdestructors.nim`, `genSink` instead treated
all assignments marked `IsReturn` as safe bitwise assignments. This bypassed
`=sink` and destination destruction regardless of whether `result` was already
initialized. The generated C for the example contained an allocation followed
by `result = NIM_NIL`, without a release of the allocated reference.

This also affects strings, sequences, and aggregates containing owned fields.
Extra ORC collections cannot repair a missing reference decrement or recover an
unreachable string payload. The refc collector can recover unreachable storage,
which explains why the same native workload behaves differently with refc.

## Reproduction and compiler identity

The defect reproduces with the pristine upstream Nim 2.4.2 compiler at
`b27dcb4f70883978e984e427cc24b64eeb7c875f`. Its saved executable is
`bin/nim-upstream`, SHA256
`7ba391fc67db32f63bb213a3b42c298f5d56b51879b8ade46bfd0c8d8908f4b1`.
The tests use the fork's current library sources. ARC also reproduces the loss,
so the independent ORC collector corrections do not account for this result.

The scoped native probe creates five payloads across nil replacement, replacement
inside a loop, normal assignment, and replacement by another owned value. It
also allocates ten 64 KiB strings and returns an empty string over each one.
All exercise scopes return before final destructor counts and occupied memory
are sampled; a returned temporary still live in a caller scope is not counted
as a leak.

| Native mode | Original payloads destroyed | Corrected payloads destroyed |
| --- | ---: | ---: |
| ORC | 2 of 5 | 5 of 5 |
| ARC | 2 of 5 | 5 of 5 |
| refc after full collection | 5 of 5 | 5 of 5 |

The baseline ORC native occupied-memory delta was 696,912 bytes, including the
probe's small reporting allocations. Exact corrected measurements, commands,
source hashes, and compiler identity are in the linked receipts below. These
are allocator occupied-byte observations, not RSS measurements.

## Correction

Upstream commit `9ab990ebf` (#26852) independently removed the same shortcut.
A compiler built from pristine upstream `afe528410` passed this fork's regression with both the C and C++ backends under ARC and ORC.
The fork takes upstream's implementation and keeps both regression files.

Remove the unconditional `IsReturn` shortcut from `genSink`. A return assignment
now follows the same destination-ownership and alias handling as an ordinary
assignment. Existing proven-first-write, explicit declaration, and no-init
optimizations remain in place. A direct `return result` continues through the
existing same-location handling, preserving moves without destroying the value
that is being returned.

The correction is intentionally independent of two additional defects found by
extending the tests: unsound first-write inference after conditional
initialization, and missing exception cleanup for fields staged by an object
constructor assignment. Their independent controls also fail with ordinary
assignments, without an explicit return expression.

## Regression and validation

`tests/arc/treturn_result_overwrite.nim` verifies first-write returns, nil and
non-nil replacement, a return from a loop, RHS access to the previous result,
self-return, a throwing RHS caught while the old result remains live, sequence
replacement, an aggregate containing an aliased field, partial aggregate field
initialization, a return of a parent-owned child, finally-block ordering, and a
move-only self-return. It checks both released ownership and the validity of
returned values. It passes under ARC and ORC with both `goto` and `setjmp`
exception handling using the candidate compiler.

From the repository root after building the corrected compiler:

```sh
bin/nim c -r --mm:orc --exceptions:goto --skipUserCfg tests/arc/treturn_result_overwrite.nim
bin/nim c -r --mm:arc --exceptions:setjmp --skipUserCfg tests/arc/treturn_result_overwrite.nim
```

The compiler itself must be rebuilt with the correction to repair ownership in
compiled compiler code. Updating the source used by an already-built embedding
host does not change that host's native reference management.

## Connection to interpreter lifetime retention

Phase isolation showed that nearly all residual native growth already occurs in
`createInterpreter`, which compiles the system module. It does not require a user
script or a VM call. A malloc-backed Valgrind run identified unreachable AST
allocation graphs: `semVarOrLet`, `semSym`, and `semProcAux` allocations were the
largest representative direct-loss anchors. Existing compiler paths such as
`foldConStrStr` and `rawFindFile` contain the exact initialized-result/explicit-
return pattern and emitted the missing cleanup in generated C.

An in-process Valgrind checkpoint immediately after interpreter destruction and
`GC_fullCollect`, before main/module cleanup, reported 17,903 definitely lost
bytes in 211 blocks plus 3,774,028 indirectly lost bytes in 51,070 blocks. Those
totals match the exit-time definite/indirect totals; the checkpoint distinguishes
this from storage released only during module teardown. Allocation-profile
figures use an intermediate comment-layout diagnostic build and are not a
measurement of the final comment-ownership representation.

## Evidence

- [Scoped reproducer](../validation/2026-11-14/metadata-roots/return_result.nim)
- [Pristine compiler reproduction](../validation/2026-11-14/metadata-roots/return-result-upstream.json)
- [Maintained compiler baseline](../validation/2026-11-14/metadata-roots/return-result-baseline.json)
- [Corrected native probe](../validation/2026-11-14/metadata-roots/return-result-fixed.json)
- [Focused regression matrix](../validation/2026-11-14/metadata-roots/return-result-regressions.json)
- [In-process allocation checkpoint](../validation/2026-11-14/metadata-roots/valgrind-checkpoint.json)
