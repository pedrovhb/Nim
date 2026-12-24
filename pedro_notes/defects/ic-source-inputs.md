# IC could accept stale source and compile-time file reads

## Symptom and reproduction

At `c948a9c0e63c187420e06ab5d7c7502036ced909`, restoring a changed file's original timestamp can leave an incremental executable unchanged.
The [focused test](../../tests/compiler/ticinputbytes.nim) writes a different value to an included file, preserves its timestamp and expects `A42`.
The stock incremental compiler printed `A12`.
Removing a file read with `staticRead` is worse. A fresh build reports `cannot open file`, while the cached program still succeeds on repeated attempts.

## Cause

The dependency scanner and scheduler compared modification times.
The scheduler ignores missing inputs, and the driver omitted deleted compile-time inputs from its new graph.
An existing semantic artifact therefore did not prove the bytes used to produce it were still available.

## Change

The scanner records an input digest after successful dependency discovery and discards the parsed output when the digest changes.
The semantic worker records the actual module source, included files and `staticRead` contents beside the resolved import list.
That record is a required output.
The driver checks it against a per-invocation digest table and removes an invalid record before scheduling.
The missing output forces the reader to run again, including after failed builds and when several configurations share a parsed cache.
The new format invalidates older incremental caches.

## Validation and limits

`mise run build` produced byte-identical release stages and passed the smoke test.
Testament passed `ticinputbytes`, `tstaticreadrebuild`, `tdiscovered_import`, `tcyclic_group` and `tmeta_smoke`.
The regression covers same-timestamp changes to an include, an import and a compile-time input, two failures after deletion, restoration and unchanged reuse.

The driver assumes the source tree remains stable during one invocation.
The proof covers byte reads recorded by the Nim source and `staticRead` paths.
It does not account for arbitrary host callbacks or process output used during compile-time evaluation.
