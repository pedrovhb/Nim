# State the actual scope of completeStruct ABI checks

## Symptom and correction

The manual says mismatched `completeStruct` fields trigger a static assertion.
That overstates the implementation: `completeStruct` is the binding author's
promise of an accurate native layout. The optional `-d:checkAbi` check compares
the C/C++ type's total size with Nim's computed size, when Nim knows it and
there is no flexible `UncheckedArray` field. It does not check field offsets
or alignment. Equal total sizes can conceal an incorrect field layout.

The correction documents those existing conditions and limits, following
`compiler/ccgtypes.nim`'s `addAbiCheck`; it changes no compiler behavior.
Original commit: `497b2ef5d4147d0e4d69aefee6fb5274f49723b0` on
`docs/complete-struct-abi`, based on
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. Only `doc/manual.md` changes.

## Reproduction and validation

Compile `tests/misc/msizeof5.nim` with `-d:checkAbi`; this should succeed.
Add `-d:caseBad` and it should fail with the existing C size assertions.
The investigation also includes a deliberately wrong same-size layout to
demonstrate the documentation gap; accepting invalid bindings is not a new
required regression behavior.

Historical validation on **2026-11-10**: both expected outcomes occurred,
including size-assertion diagnostics for `BadImportcType`, `Foo2`, `Foo5` and
`Foo6`. The edited manual rendered successfully with `nim md2html`, and the
changed paragraph was inspected. Evidence retains an initial unsuccessful
`rst2html` parser choice and unrelated existing render warnings. Independent
source review and diff checks passed; no full compiler suite was claimed.

Fresh validation on **2026-11-13** with upstream `b27dcb4f7` (Nim 2.4.2)
confirmed the successful good-layout compilation and the expected bad-layout
size-assertion rejection. The integrated manual rendered successfully with
`nim md2html`. These three checks matched their expected outcomes.

## Evidence

- [Original proposed correction and boundaries](../prepared_prs/complete-struct-abi.md)
- [Exact historic commands and results](../prepared_prs/complete-struct-abi/validation.json)
- [ABI documentation investigation](../vm_interop/documentation_contracts.md)
- [Fresh ABI checks and manual render](../validation/2026-11-13/prepared-fixes-current.json)
