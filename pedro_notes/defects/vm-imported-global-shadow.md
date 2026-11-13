# Imported native globals acquire an incorrect VM-owned shadow

## Symptom and expected behavior

In an embedded evaluator, declaring an imported native variable before its first
use creates a zero-filled VM allocation with the same symbol identity. A host
scalar initialized to 17 therefore reads as 0; adding 25 changes the VM shadow
to 25 while the native scalar remains 17. A first reference from a `static`
block happens to resolve the real native address first and hides the problem.

The declared native variable should refer to the native storage when both libffi
support and `compiletimeFFI` are enabled. Without that feature, accessing it
should produce the existing unsupported-import diagnostic. An unused declaration
should remain lazy and require neither symbol resolution nor FFI permission.

## Cause and correction

`compiler/vmgen.nim:genVarSection` eagerly puts an allocation in `globalAddrs`
before its existing `importcCondVar` check. `globalAddress` subsequently sees that
allocation and skips its lazy native-symbol resolution, including the feature
gate. Skip eager allocation for imported variables, leaving resolution to
`globalAddress`. Remove the now-redundant later imported-variable alternative.

This changes one allocation decision, not the native ABI, pointer provenance,
feature policy, or lifetime of borrowed foreign storage.

## Regression and provenance

`tests/compilerapi/tvmimportedglobals.nim` checks an unused unresolved import,
an ordinary global, and rejection of an accessed import with FFI disabled.
With a host built using `-d:nimHasLibFFI`, it also checks unprimed and statically
primed native reads/writes and asserts the actual native variable changed.

The defect and three-line experimental correction were first measured against
Nim `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` in
`/bprojs/nim_vm_lab`, commit `709073e4a6d02f1b6af1dbef7d2f9074e09d3d4e`.
The lab report is `docs/ffi-and-engine.md`; its `results/ffi.json` preserves all
six overlay controls. The maintained fork ports that correction to upstream
`b27dcb4f70883978e984e427cc24b64eeb7c875f` (Nim 2.4.2).

On 13 November 2026, the regression was compiled against the current source
using the pristine Nim 2.4.2 compiler, both without libffi and with libffi 3.8.0.
Both unpatched hosts failed at the assertion requiring the disabled-feature
diagnostic: source access silently used the shadow allocation. After the repair,
both hosts passed. The libffi host additionally read 17, wrote 42, and verified
that the actual native global became 42 for both unprimed and primed access.
Unused imports and ordinary globals remained valid.

[The complete command/output record](../validation/2026-11-13/vm-imported-globals.json)
includes compiler and before/after source hashes. This is a Linux x86-64 C/ORC
embedding regression; it is not a claim about other native ABI configurations.

Run the ordinary regression from the repository root:

```sh
bin/nim c -r --skipUserCfg --mm:orc tests/compilerapi/tvmimportedglobals.nim
```

The optional native-memory controls require the existing Nim `libffi` package,
`-d:nimHasLibFFI`, and an available native libffi library. The recorded command
uses the host's verified Nix library explicitly. Native export visibility is
enabled by the test on Linux/BSD.
