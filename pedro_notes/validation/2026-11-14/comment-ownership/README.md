# Node-owned comment controls

Run from `/bprojs/nim_repo`. The canonical native compiler is `bin/nim`; the
test and probe import the current compiler modules. Generated products belong
under the ignored `pedro_notes/.build/comment-ownership/` directory.

## Regression

```sh
bin/nim c -r --mm:orc -d:release -d:nimCompilerOwnedComments \
  --skipUserCfg --skipParentCfg --noNimblePath --parallelBuild:2 \
  --nimcache:pedro_notes/.build/comment-ownership/orc-owned-cache \
  --out:pedro_notes/.build/comment-ownership/orc-owned \
  tests/compilerapi/tvmcommentownership.nim
```

Repeat with `--mm:refc` and distinct output/cache paths. The third regression
configuration adds `-d:nimCompilerCycleTracking` to the ORC command. A run without
`nimCompilerOwnedComments` is an expected failing control for native allocation
recovery; its normal side-table behavior is intentionally preserved.

## Isolated comment allocations

```sh
bin/nim c --mm:orc -d:release -d:nimCompilerOwnedComments \
  -d:commentExplicitDrop --skipUserCfg --skipParentCfg --noNimblePath \
  --parallelBuild:2 \
  --nimcache:pedro_notes/.build/comment-ownership/measure-orc-box-cache \
  --out:pedro_notes/.build/comment-ownership/measure-orc-box \
  pedro_notes/validation/2026-11-14/comment-ownership/measure.nim
pedro_notes/.build/comment-ownership/measure-orc-box nodes
```

The same probe without `nimCompilerOwnedComments` measures the default side
table. Repeat both configurations under refc. `commentExplicitDrop` clears the
native sequence roots before collection, avoiding conservative refc retention
of the last sequence through stale stack contents. This drops source references;
it does not clear comments or mutate any global compiler table.

Add `-d:commentCycleProbe -d:nimCompilerCycleTracking` to the owned-comment ORC
build to make every source node self-cyclic. The recorded control returns to
its initial occupied-memory level after each round, including its comment boxes.

For a complete-interpreter workload, add `-d:commentLifetimeProbe` at native
compile time and run the resulting executable with `lifetimes`. That mode
creates, evaluates, calls, disposes, and drops references to twelve independent
interpreters. It can be combined with `nimCompilerCycleTracking`; it includes
other compiler metadata and is not an isolated comment-allocation test.

`measurements.json` preserves the initial inline-string candidate, conservative
root controls, and final sparse-box measurements. `results.json` preserves the
pre-fix failure, the intermediate test stage, and the final regression matrix.
Their source hashes distinguish those stages. The final implementation lives in
`compiler/ast.nim` and `compiler/astdef.nim`; this probe uses no source override.
