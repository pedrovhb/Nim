# Compiler source storage cannot be supplied by an embedding host

## Symptom and expected behavior

An embedding host could supply the main module as a string stream, but source
resolution and loading still reached native files for the system module,
transitive imports, includes, source filters, diagnostic excerpts, package
identity and `staticRead`. Supplying a stream therefore did not make a source
tree independent of the native filesystem. Browser hosts had to provide an
emulated filesystem even when they already owned all source bytes.

The compiler should keep its existing language semantics and search order while
allowing an embedding host to supply source storage. A missing virtual file must
remain missing even if a native file with the same path exists.

## Repair

`ConfigRef.sourceProvider` is an optional `SourceProvider` with synchronous
`exists`, `read` and `canonicalize` callbacks, plus optional `listFiles` for
`.nimble` package identity. `createInterpreter` accepts it as a trailing optional
argument and installs it before compiling the system module. Without a provider,
the native paths retain their existing behavior.

`canonicalize` defines stable source identity for compiler path spellings. Real
sources use absolute IDs. The callback also handles relative or pseudo names
supplied by a host; it may retain pseudo names or reject them with `OSError`.
`exists` and `read` receive canonicalized identities. `read` returns owned Nim
strings and raises `IOError` for unavailable contents. Empty source paths are
rejected before invoking the provider. `listFiles` returns immediate file
children in the provider's preferred order; nil means no package candidates.
There is no native-storage fallback in provider mode.

The compiler's existing module resolver calls `sourceExists`; source parsers,
filter detection and the interpreter facade use `openSource`. Diagnostic
excerpts and `staticRead` use `readSource`. Source hashes use the provider's
actual selected bytes, including dirty editor sources, under the original
dependency identity. Package discovery uses the provider's listing callback.
No import resolver, parser, semantic checker or VM is duplicated in the host.

## Regression and validation

`tests/compilerapi/tsourceprovider.nim` snapshots the matching standard library
into a memory map before interpreter creation. Its virtual root does not exist
on disk and its callbacks perform no filesystem access. The fixture checks the
system module, `std/strutils`, transitive relative imports, an include,
`staticRead`, canonical identities, package identity, diagnostics, explicit
relative-import failure, and rejection of an existing native file outside the
map. Fresh graphs observe updated contents; a dirty imported source controls
execution, diagnostics and the recorded dependency hash. Diagnostic cases
exercise empty files, LF, CRLF, CR, blank lines and end-of-file positions.

The focused regression passes under ORC and refc, including empty-path checks
that ensure no provider callback receives an empty source identity. The existing
native-default `tcompilerapi.nim` control passes with its expected output, and
`nim check -d:nimpretty compiler/msgs.nim` verifies the alternate diagnostic
source-content path. Exact commands and outputs accompany the integration
receipts.

## Deliberate boundary

This is a compiler **source-storage** API. Runtime script `readFile`, filesystem
queries and other OS callbacks remain separate, including when user macros
invoke those operations. Native compiler configuration discovery, NIF caches,
generated output files, linker inputs and process execution are not redirected.
The host supplies explicit standard-library and application search paths.

The provider and source snapshot remain stable within a compiler graph. Existing
dirty-file selection works, but this change adds no live-edit invalidation
protocol, asynchronous loader or distributed cache. Create a fresh graph for a
new source snapshot. The browser may continue using Emscripten MEMFS while this
API provides a separately tested route to host-owned source maps.
