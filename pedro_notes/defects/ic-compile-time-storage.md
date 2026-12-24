# IC lost writes to compile-time globals

## Symptom

On the unmodified fork at `c948a9c0e63c187420e06ab5d7c7502036ced909`, a producer with `var count {.compileTime.} = 1`, `static: inc count, 2` and a macro returning `newLit(count)` printed 1 through an importing module.
Classic compilation printed 3.
Even a clean IC cache and disabling the interface gate reproduced the wrong value.

The [regression](../../tests/compiler/ticcompiletimewrites.nim) changes a static assignment so an importing module's compile-time assertion should fail.
The previous IC path reported success after the edit and on a second build of the broken program.

## Cause and change

`semStaticStmt` evaluates the statement and replaces it with a discard.
The serialized module retains the global's initializer and explicit macro-cache actions, but has no record of these writes into VM memory.
Replaying only the initializer loses the final value.
An edit to the discarded statement can leave the semantic bytes and both original fingerprints unchanged.

Dependency discovery now records a conservative decision alongside each content-validated scan.
For compile-time variable and let declarations it selects a single semantic graph before scheduling workers.
An immutable binding may still reach mutable data.
The `nimvm` magic has no such storage and stays eligible.
The driver uses its existing configuration in-process and a separate cache with a fresh C build.
This avoids running the program's static code once in a worker and a second time in a fallback.
If a macro creates storage invisible to the scan, semantic checking rejects it and directs the caller to `--ic:off`.

## Validation and scope

`mise run build` produced matching release stages and passed the smoke test and Testament cases `ticcompiletimewrites`, `ticinputbytes`, `ticstructuralreads`, `tcompiletimeglobal` and `tmacrocacheproc`.
The regression covers `nim c --ic:on` and `nim ic`, single evaluation, repeated failed assertions, repair and explicitly rejected generated storage.
Direct probes with a static write, a macro-driven write and a write from a transitive importer all returned 3.
A generic concept control retained its NIF pipeline.

This choice can fall back for declarations in inactive branches.
Its purpose is to preserve whole-program state semantics without guessing how to merge independent VM heaps.
