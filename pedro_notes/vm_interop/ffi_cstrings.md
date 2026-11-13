# NIM-VM-FFI-001 — unregistered foreign cstrings become empty text and compare equal

## Confirmed observations

The original [returned-cstring reproduction](repros/ffi_returned_cstring.nim) reproduces with both FFI-enabled compilers:

- Baseline: `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04`; [result](results/baseline-ffi-returned-cstring.json).
- Requested checkout: `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`; [result](results/current-ffi-returned-cstring.json).

The current variant was built from the requested source without modifications, with `-d:nimHasLibFFI`, the existing pinned libffi binding `240db71d0e7f3da74958ac120f47fcc6f1b65b24`, and the existing native libffi 3.8.0 library. [Build provenance](results/ffi-build.json) records the exact command, library/binary hashes, version and diagnostics. This is a direct variant build, not a completed `koch boot` fixed-point test. Client programs additionally enable `--experimental:compiletimeFFI`.

Both versions print:

```text
compile-time: (isNil: false, nativeLength: 25, nimLength: 0, text: "")
runtime:      (isNil: false, nativeLength: 25, nimLength: 25, text: "No such file or directory")
```

The pointer is non-null and native `strlen` reads 25 characters from it. Thus the imported function is working; the mismatch lies in how the VM reads the returned address.

### Pointer-provenance control

[ffi_cstring_provenance.nim](repros/ffi_cstring_provenance.nim) compares:

1. `strerror(2)`, whose text is stored outside the VM's registered memory.
2. `strchr("prefix:vm", ':')`, which returns an interior pointer into VM-owned constant text.
3. A null result from `strchr`.

At compile time the first gives native length 25 but VM length 0. The interior pointer produces `:vm` and length 3 correctly; null produces empty text and length 0. At runtime all results agree with the C functions. The same observations hold on both revisions: [baseline](results/baseline-ffi-provenance.json), [current](results/current-ffi-provenance.json).

With `-d:readExternalByte`, reading `external[0]` produces an ordinary VM `attempt to access an invalid address` diagnostic instead of returning a character. See [baseline](results/baseline-ffi-read-byte.json) and [current](results/current-ffi-read-byte.json). This contrasts with `len` and `$`, which silently hide the unreadable address.

### The failure also changes equality

A new [equality reproduction](repros/ffi_external_equality.nim) obtains two distinct error strings. C's own comparison proves they differ, but Nim's compile-time cstring equality says they are equal:

```text
compile-time: (nativeDifferent: true, nimEqual: true)
runtime:      (nativeDifferent: true, nimEqual: false)
```

Both revisions reproduce this: [baseline](results/baseline-ffi-equality.json), [current](results/current-ffi-equality.json). This is the same helper failure, not a separately inferred comparison issue.

## Source explanation

`compiler/vmffi.nim::callForeign` lets libffi write a return value, widens it as needed, and stores it into the VM result slot. For pointer-shaped results it stores the address. It does not register the pointed-to memory.

`FfiSite.ret` retains a `MemKind`; a cstring and an ordinary pointer both map to `mkPtr`. The return path therefore lacks even the original semantic distinction that would be needed for a specialized cstring policy, besides lacking a pointee extent and lifetime.

`compiler/vmmem.nim::canRead` only accepts addresses in known VM regions. `registerForeign` exists, but the in-tree use examined here is `vmgen.globalAddress` for imported global variables whose storage size is known. It does not register arbitrary pointer return values or their pointees.

`compiler/vm.nim::readCString` scans while `q != 0 and canRead(..., q, 1)`. It returns an initially empty string when the first byte is outside a registered region, and can return a prefix if a region ends before a terminator. It does not distinguish those conditions from a valid terminator.

The `opcCStrToStr`, `opcCStrLen` and `opcCStrEq` handlers all use this helper. Two non-null unregistered addresses therefore compare as two empty strings. Direct indexed reads use the normal checked-memory path and fail visibly, as the control demonstrates. The separate `vmvalue.loadValue` cstring-to-AST path also uses checked reads rather than silently accepting an unregistered byte.

The helper also serves `vm.nim::exceptionName`, outside these string opcodes. A change to its failure behavior must audit exception reporting as well as ordinary expression evaluation.

## Mechanical symptom versus conceptual design

There are two distinct concerns:

- **Failure semantics:** an invalid/unreadable non-null string should not silently become a valid empty value or compare equal to another unreadable value. A focused diagnostic repair can address this independently.
- **FFI pointer support:** deciding which foreign memory a returned pointer denotes, how far it may be read, who owns it and when it stops being valid requires a deliberate FFI contract. A raw pointer-sized return is insufficient to infer all of this.

The explicit FFI feature already permits native calls. That does not mean every arbitrary integer-to-pointer cast should become readable merely because a foreign call occurred somewhere in the program.

## Fix directions and correctness traps

A narrow first PR could make `readCString` distinguish null/terminated input from invalid memory, aligning silent string operations with indexed reads. Preserve valid empty strings and null behavior. That changes the observed failure into an error; it does not claim to implement returned-cstring support.

A separate FFI-support PR should retain semantic return metadata and define an approach for borrowed strings, owned allocations, interior pointers and explicit bounds. Possible mechanisms include registering known extents, providing typed host adapters that materialize values at the boundary, or an explicitly trusted cstring-read operation under the FFI contract. The choice should be reviewed against the VM's existing pointer model.

Specific hazards:

- Calling native `strlen` can discover the length of a valid NUL-terminated foreign string, but is not an independent proof that an arbitrary pointer is valid.
- Silently replacing the returned pointer with a VM-owned copy changes pointer identity, aliasing and ownership. It can break APIs that expect the original pointer to be passed back or freed.
- Registering a borrowed range indefinitely can leave readable metadata after the owner frees or reuses that memory. Reused buffers can also change length.
- Region registration must handle overlap and interior pointers. `registerForeign` currently avoids adding a range when its start is already registered; that alone is not a complete policy for resized/overlapping foreign buffers.
- Existing `rgForeign` regions are writable under `canWrite`. Borrowed constant C text should not gain broader writable permissions accidentally during a read-support fix.
- Native return values can point into already-registered VM memory, as the `strchr` control shows. That case must continue to work without duplicate ownership or region entries.
- Imported variables with pointer values register the variable's slot, not automatically the storage reached through the pointer.
- Target width, calling conventions, and the feature-disabled path must remain intact; redesigning generic pointer passing is a much larger change than diagnosing bad cstring reads.
- Invalid exception-name storage must not cause recursive failures while the VM is already constructing or reporting an error. The `exceptionName` caller needs an explicit policy if `readCString` starts reporting invalid memory.

These are concrete consequences of the source architecture, not claims that every case was exercised in this round.

## Suggested PRs and tests

Keep invalid-cstring diagnostics and foreign-pointer support separable. The former has a clear local correctness goal; the latter needs an accepted ownership/lifetime model. Neither belongs in the `execCmdEx` callback or host-global replacement PR.

Regression tests should include null, empty and ordinary VM strings; a foreign call returning a pointer inside VM memory; genuinely external borrowed text; `len`, `$`, equality and indexing; and explicit invalid-pointer diagnostics. Any owned-allocation support needs allocation/free and address-reuse tests. Platform-conditioned native helpers may be preferable to asserting the exact English `strerror` text. The current evidence is Linux x86-64 with libc; the tests assert meaningful relationships rather than relying on the wording except when recording observed output.

