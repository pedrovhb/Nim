# `pipelines.nim` stores `checkModuleEntries` in module-global mutable state

## Symptom and expected behavior

`compiler/pipelines.nim` held `var checkModuleEntries: seq[CheckModuleEntry]` as
a module-level global variable to collect checked modules for
`runCheckDestructors` during `nim check`. Although `compilePipelineProject`
saved and restored the global via `defer`, storing per-compilation state in a
module global breaks reentrancy when multiple `ModuleGraph` sessions coexist
(for example, embedded hosts, concurrent threads, or nested checks across
separate graphs).

Check-entry accumulation belongs to the `ModuleGraph` instance being compiled
so separate graphs remain completely isolated while nested invocations on the
same graph still save and restore `graph.checkModuleEntries`.

## Source-level cause

`CheckModuleEntry` and `var checkModuleEntries: seq[CheckModuleEntry]` were
declared at module scope at lines 24–28 of `compiler/pipelines.nim`.

## Repair

- `compiler/modulegraphs.nim`: exported
  `CheckModuleEntry* = tuple[module: PSym, idgen: IdGenerator, stmts: PNode]`
  and added `checkModuleEntries*: seq[CheckModuleEntry]` on `ModuleGraph`.
- `compiler/pipelines.nim`: removed the module-global `checkModuleEntries`
  variable and updated all accumulation, save/restore, and
  `runCheckDestructors` sites to use `graph.checkModuleEntries`.

## Validation

Verified that `compiler/pipelines.nim` and `tests/compilerapi/tsourceprovider.nim`
compile and pass cleanly under ORC with cycle tracking and owned comments:
```sh
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_test_cache tests/compilerapi/tsourceprovider.nim
```

## Remaining limitations

None; `ModuleGraph` now owns its check-destructor entries directly with zero
module-global mutable state in `pipelines.nim`.
