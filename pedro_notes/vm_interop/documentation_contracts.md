# Documentation contracts: compile-time execution and completeStruct

These are two independent documentation corrections, not evidence that both runtime behaviors need implementation changes. Both original reproductions were rerun on Nim `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` and `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`.

## NIM-DOC-VM-001 — compile-time ref/cast restrictions are categorical and stale

[Reproducer](repros/vm_reference_and_cast.nim), [baseline result](results/baseline-ref-cast.json), [current result](results/current-ref-cast.json).

Both compilers print:

```text
compile-time ref object = 42
compile-time float cast = 1065353216
```

The program allocates and mutates a `ref object` while computing a constant and reinterprets `float32(1.0)` as `uint32`. In contrast, `doc/manual.md::Restrictions on Compile-Time Execution` lists the cast operator and reference/pointer types as wholly unavailable.

Current implementation evidence is more specific than that prose:

- `compiler/vmgen.nim::genCast` handles integer/pointer bit reinterpretations, checked-size float/integer reinterpretations, and a memory-based fallback. Some combinations receive dedicated diagnostics.
- `compiler/vm.nim` implements `opcNewRef`, reference-count operations, and disposal; `compiler/vmmem.nim` supplies reference storage.
- Foreign calls have both build capability and client-feature gates; see the separate [FFI report](ffi_cstrings.md).

The correction should replace the categorical list with operation-specific, verified restrictions and link the native-FFI gate where appropriate. Do not replace it with a blanket claim that every runtime operation works at compile time. These tests did not adjudicate all methods, closure iterators, pointer arithmetic, target/host layout differences, or casts.

**Blast radius:** documentation readers and examples, with no executable semantic change required. Preserve the distinction between language evaluation contracts, current VM capabilities, and optional extensions. A small tested example for each removed prohibition supports the change. This should be its own documentation PR or a narrowly scoped compile-time-documentation PR, not bundled into VM memory fixes.

## NIM-DOC-ABI-001 — completeStruct does not validate all field layouts

[Reproducer](repros/complete_struct_layout.nim) and [header](repros/layout.h), [baseline result](results/baseline-complete-struct.json), [current result](results/current-complete-struct.json).

The C header declares `left, right`; Nim deliberately declares `right, left`, both as `uint16`. With `-d:checkAbi`, both revisions compile and print:

```text
field access works: 7
Nim compile-time offset: 2
C layout offset: 0
```

Both structures occupy four bytes. C field access follows C's member names, while Nim's compile-time `offsetof` follows the supplied Nim layout.

`doc/manual.md::CompleteStruct pragma` correctly makes exact layout the binding author's contract, then overstates the check by promising a static assertion whenever fields disagree. `compiler/ccgtypes.nim::addAbiCheck` instead:

1. Requires `-d:checkAbi`.
2. Requires a known Nim size.
3. Excludes object layouts containing flexible `UncheckedArray` fields.
4. Emits `NIM_STATIC_ASSERT(sizeof(C_type) == Nim_size, ...)`.

It does not emit a field-offset assertion or a general alignment/member-type validation. Thus the promise is too strong even with the checking flag, and the automatic-looking wording also omits that flag.

The intentionally incorrect binding violates `completeStruct`'s input contract. The result is therefore a reproducible documentation overstatement, not proof that the compiler must infer an arbitrary external C declaration.

**Recommended scope:** correct the prose to describe a caller-supplied completeness/layout promise and the limited optional size check. Keep any enhancement to ABI diagnostics separate. That enhancement would need to handle imported field names, unions, bitfields, packed layouts, flexible arrays, C++ non-standard-layout classes, and target-specific alignment. Some fields cannot legally be passed to `offsetof`; a universal generated offset assertion is not a trivial extension.

**Regression considerations:** retain the equal-size swapped-field demonstration as evidence; a test asserting that an invalid binding must compile would unnecessarily enshrine today's diagnostic limitations. For an implementation enhancement, use a genuinely mismatching-size case to preserve existing `checkAbi` behavior and add carefully scoped supported-layout tests. This investigation checked generated-source behavior through the named source routine and ran the equal-size case; it did not claim a full ABI matrix.

