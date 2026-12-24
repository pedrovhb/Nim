# IC reused constants computed from a previous environment

## Reproducer

`const mode = getEnv("PERF_TOGGLE")` returned the original setting after changing the variable and rebuilding in the same cache at `c948a9c0e63c187420e06ab5d7c7502036ced909`.
Fresh classic compilation reflected the change immediately.
In the [regression](../../tests/compiler/ticenvreads.nim), the first build sees an absent key.
After setting the key to `one`, the old incremental executable printed `absent false one` instead of `one true one`.

## Cause and change

Comparing module and file contents cannot validate environment values observed in the compiler VM.
The callbacks for `getEnv`, `existsEnv` and environment iteration mark their semantic worker as having observed the environment.
The `.s.deps.bif` record carries only a flag.
The next invocation runs that reader's semantic group again, allowing the resulting interface and implementation fingerprints to decide whether downstream work is necessary.
An ordinary runtime call never enters these callbacks.

## Validation and limits

The test probes a compile-time helper, an independent presence check and a runtime-only reader.
It verifies appearance, replacement and removal of a variable and checks that the runtime-only module stays cached.
`mise run build` produced byte-identical release stages and passed the smoke test.
Testament passed `ticenvreads`, `ticconfiginputs`, `ticinputbytes` and both `tnimrepl` variants (ORC and refc).
The new metadata contains no environment keys or values, although the compiled program can incorporate its observed values.
The guard does not replay environment writes across processes or track arbitrary external commands.
