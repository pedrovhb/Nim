# Large VM heap allocations use inconsistent accounting units

## Symptom and cause

`VmMemory.bytesInUse` can drift below zero after allocating and freeing large
blocks whose requested size is not a multiple of 16. For example, a 65,545-byte
request reserves a 65,552-byte payload. `rawHeapAlloc` adds the requested size
to the counter while `heapDealloc` subtracts the aligned size stored in its block
header. Every such allocate/free pair therefore subtracts seven extra bytes.

This was found while measuring failed-call cleanup on upstream Nim 2.4.2
`b27dcb4f70883978e984e427cc24b64eeb7c875f`. It is an accounting defect independent
of the ownership and unwinding defects under investigation. It can obscure a
small leak or falsely suggest that successful cleanup releases unrelated data.

## Correction and contract

Charge the aligned payload size at allocation time. This matches the stored
block header, deallocation, and the existing small-block behavior. The counter
measures live payload capacity, including alignment/size-class padding; it does
not include block headers, reserved chunk capacity, compiler metadata, or RSS.
The change does not alter any allocation address, native storage size, or
ownership behavior.

## Regression

`tests/compilerapi/tvmheapaccounting.nim` covers small blocks, the 32 KiB boundary,
three unaligned large sizes, two simultaneously live blocks, and growing a large
allocation. It checks the counter against each allocation's actual payload size
and requires zero after all blocks have been freed.

Run from the repository root:

```sh
bin/nim c -r --skipUserCfg tests/compilerapi/tvmheapaccounting.nim
```

On 13 November 2026, the regression failed before the change at size 32,769:
the counter reported 32,769 while the allocated payload was 32,784 bytes.
After the correction, all size, free-order, and reallocation assertions passed
and the final counter returned to zero. The test used the pristine Nim 2.4.2
compiler to compile the before/after allocator source under native C/ORC.

[Exact command and captured output](../validation/2026-11-13/vm-heap-accounting.json)
are retained with the source identity. The existing explicit-disposal API is used
only to release the test's reserved chunks after the accounting checks.
