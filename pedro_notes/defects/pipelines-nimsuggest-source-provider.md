# `pipelines.nim` bypasses `SourceProvider` when hashing modules under `-d:nimsuggest`

## Symptom and expected behavior

When compiled with `-d:nimsuggest`, `processPipelineModule` in
`compiler/pipelines.nim` called `sha1.secureHashFile(filename)` directly on the
resolved module path. When `ConfigRef.sourceProvider != nil` (virtual/in-memory
source trees, overlay editors, or WASI hosts), the path does not exist on the
native filesystem (or has stale disk contents), causing an `IOError` or hashing
stale disk bytes instead of the provider's bytes.

The `nimsuggest` file-hash update should read module contents through
`graph.config.readSource` whenever `graph.config.sourceProvider != nil`,
matching the `cachedFiles` hash computation later in `compiler/pipelines.nim`.

## Source-level cause

Lines 650–652 of `compiler/pipelines.nim` invoked `sha1.secureHashFile(filename)`
unconditionally under `when defined(nimsuggest)` without checking
`graph.config.sourceProvider`.

## Repair

When `graph.config.sourceProvider == nil`, retain `$sha1.secureHashFile(filename.string)`.
When `graph.config.sourceProvider != nil` and `graph.config.sourceExists(filename)`,
hash the provider bytes via `$sha1.secureHash(graph.config.readSource(filename))`.

## Validation

Extended `tests/compilerapi/tsourceprovider.nim` to assert under
`when defined(nimsuggest)` that `msgs.getHash(dirtyConf, leafIndex)` matches
`$secureHash(memory.files[key(dirty)])` with zero host filesystem access.

Verified with both default and `-d:nimsuggest` builds:
```sh
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_test_cache tests/compilerapi/tsourceprovider.nim
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimsuggest -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_test_cache_sug tests/compilerapi/tsourceprovider.nim
```

## Remaining limitations

When `stream != nil` is supplied for a virtual buffer whose path does not exist
in `sourceProvider`, the hash update is skipped rather than raising `IOError`.
