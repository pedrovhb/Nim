# Probe for process-wide AST comment retention

This is an isolation experiment, not a compiler fix. `config.nims` copies
`compiler/ast.nim` into the ignored `.build` directory and appends two probe
functions. One counts entries/string bytes in the private `gconfig.comments`
table; the other discards that table inside the probe process only. It never
edits canonical compiler source.

Build from this directory with the preserved upstream compiler and the current
fork library/compiler modules:

```sh
/bprojs/nim_repo/bin/nim-upstream c -d:release --mm:refc \
  --skipUserCfg --skipParentCfg --noNimblePath --hints:off \
  --lib:/bprojs/nim_repo/lib --nimcache:.build/refc-cache \
  --out:.build/refc lifetimes.nim
.build/refc retain
.build/refc reset
.build/refc retained-node
```

Repeat with `--mm:orc` and separate `orc-cache`/`orc` outputs. Compile the two
variants sequentially because the local config materializes the same normal
AST overlay file. Each runtime mode starts in a fresh process. Both lifetime
modes perform exactly one `GC_fullCollect` after each of twelve instances.

For the combined cycle-tracing control, compile with `--mm:orc
-d:commentTraceAst`, a separate `ast4-cache`, and an `orc-ast4` output, then run
both `retain` and `reset`. The original measurement removed `acyclic` only from
`TNode`, `TSym`, `TType` and `TScope` in a probe-only `astdef.nim` overlay.
If the checkout now exposes `nimCompilerCycleTracking`, the config selects
that equivalent opt-in instead. Normal, historical AST4 and current opt-in
overlays use separate directories, preventing a leftover redirected module
from changing an ordinary relative import in another variant. The original
configuration text remains in the recorded JSON evidence.

The `retained-node` control demonstrates why unconditional global clearing
cannot be an interpreter-disposal implementation: an existing caller-owned
node loses its comment even though the node remains alive. The lifetime
comparison intentionally accepts that invalidation only in an isolated probe
that never uses old nodes again.

Results and interpretation are in the
[defect note](../../../defects/ast-comment-retention.md) and
[machine-readable record](../vm-comment-retention.json).
