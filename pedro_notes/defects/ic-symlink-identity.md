# IC used two identities for one symlinked source

## Symptom and reproducer

On Linux at `c948a9c0e63c187420e06ab5d7c7502036ced909`, a compiler source tree with `dist` linked to the matching toolchain dependencies failed to build with `nim c --ic:on compiler/nim.nim`.
After scheduling the discovered imports, the driver reported that rescheduling made no progress, listing 22 missing module suffixes.

The [focused regression](../../tests/compiler/ticsymlink.nim) creates a directory symlink `view` to `vendor`, imports `view/answer` and follows a second import inside that module.
The ordinary compiler and an incremental build through `vendor` both produce 42.
The unmodified IC build through `view` failed to produce the declared semantic outputs for `answer` and `helper`.
An equivalent problem affected `--lib` through a symlink.

## Cause and change

`deps.toPair` derived the scanner's suffix from a lexically normalized path, whereas the semantic worker used `fileInfoIdx` to register the canonical source.
The scanner could consequently schedule both the alias and its target even though both workers wrote the same BIF.

Discovery now uses the compiler file table for the source path and hashes that same path.
Nested imports and include recursion use the resolved source too.
The driver, `nim track` include lookup and backend standard-library lookup agree with semantic registration.

## Validation and limits

`mise run build tests/compiler/ticsymlink.nim tests/ic/tmeta_smoke.nim tests/ic/tpathorder.nim` passed both release stages, the smoke test and all three focused cases.
The regression covers a cold build, an edit through the link, a repeated build and a symlinked standard library.
The two release binaries matched byte for byte.
This validation covers a stable link during each invocation on Linux.
It does not establish the behavior of concurrent retargeting or changes to a virtual source provider.
