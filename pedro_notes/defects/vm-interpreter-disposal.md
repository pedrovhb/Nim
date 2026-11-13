# Explicit VM and interpreter disposal

## Defect and baseline

On upstream `b27dcb4f7` (Nim 2.4.2), `compiler/nimeval.nim` exposes
`destroyInterpreter`, but its implementation is a no-op. `compiler/vmmem.nim`
allocates stack segments, global and constant arenas, heap chunks, large heap
blocks, and procedure-address storage through `alloc0`. Dropping the managed
`Interpreter` reference does not release those allocations. The interpreter's
module graph and VM context also refer to one another, and callbacks can retain
the interpreter. Disposing only the raw heap would leave both managed state and
usable-looking addresses behind.

The earlier runtime lab measured the practical consequence: twelve repetitions
of `createInterpreter`, script load, a routine call, `destroyInterpreter`, dropping
local references, and `GC_fullCollect` increased native occupied memory from
28,368 to 126,199,248 bytes. That historical run used Nim 2.4.1 `6c76449e`; the
relevant missing disposal implementation is unchanged on the upstream baseline
above. RSS is a separate measure and also includes allocator retention.

## Ownership and correction

`disposeMemory(m: var VmMemory)` releases each remaining owned region at its
original allocation base, then resets the allocator and its managed handle
tables. The existing region registry supplies the ownership boundary:

| Region kind | Disposition |
| --- | --- |
| `rgStack` | Free the complete stack segment |
| `rgGlobals`, `rgConst` | Free the complete bump arena |
| `rgHeapChunk` | Free the complete small-allocation chunk |
| `rgBigBlock` | Free the complete remaining large allocation |
| `rgProcs` | Free the procedure-address arena |
| `rgForeign` | Forget registration; leave the borrowed native allocation alone |

Large blocks already freed by `heapDealloc` have been removed from the region
registry, so they are not freed again. Freed small blocks remain part of their
owned chunk. Resetting `VmMemory` drops its free lists, stack state, counters,
node/type/procedure handles, and region registrations. Repeated disposal is
harmless, and a reset allocator can be used again as an empty allocator.

The public facade's `destroyInterpreter` invalidates the shared interpreter
object, detaches `graph.vm`, disposes VM storage, and resets both the retained
context and graph objects. This explicitly breaks graph/context/callback
retention and makes aliases observe the disposed state. Nil and already disposed
interpreters are accepted; subsequent facade operations raise `ValueError`.
Already materialized host `PNode` values retain their own managed storage.

A private facade activity count covers script loading, routine calls, global
value conversion, and exported-symbol iteration. `destroyInterpreter` raises
`ValueError` while one of those operations is active, including while it is
inside a native callback or diagnostic hook. The count is restored by `finally`
when the operation raises. This is needed around semantic analysis as well as
bytecode dispatch: a diagnostic hook can run before the VM dispatcher is entered.

## Contract and limits

This API releases storage. It does not execute interpreted global destructor
hooks, invoke host resource cleanup protocols, unload libraries, or call
destructors on borrowed foreign allocations. Hosts that own external resources
must release those resources through their own explicit protocol before disposal.

Every address and VM handle obtained from a disposed allocator is invalid,
including addresses into its globals, constants, heap, stack, and procedure
arena. Its foreign registrations are also gone even though the corresponding
native allocations remain owned by the caller. Treat a `VmMemory` as a single
owner; copying its raw-owning state and disposing both copies is not supported.

The facade guard protects facade operations. It is not a lock, and it does not
make interpreters safe for concurrent access. A caller that retains a raw `PCtx`
or invokes lower-level compiler APIs must ensure that no execution, callback,
or borrowed access is active before calling `disposeMemory` or destroying the
owning facade. Low-level hosts must also clear their context/graph references;
`disposeMemory` intentionally owns only the allocator.

The failed-load regression concerns an already-created interpreter whose
`evalScript` diagnostic hook raises. Constructor exception safety is not changed:
`createInterpreter` compiles the system module before returning a handle and
offers no user error hook at that stage; ordinary initialization errors still
follow the compiler's existing `msgQuit` path. This change does not claim to
recover from a native exception escaping a partially constructed interpreter.

## Regression coverage and validation

`tests/compilerapi/tvmdestroy.nim` runs under both `--mm:orc` and `--mm:refc`.
It covers all owned region kinds, early freeing of a large block, multiple stack
segments, borrowed native memory, managed handle tables, repeated disposal, and
reuse of an emptied allocator. It also checks native `getOccupiedMem`, rather
than relying only on reset VM counters, across eight allocation/disposal cycles.

Facade cases retain interpreter aliases, the graph, the context, and a
materialized one-million-character string. Disposal clears the retained graph
and context, rejects subsequent facade operations, and preserves that independent
host string. Additional cases reject disposal from a compile-time callback, a
script-load callback, a routine callback, a suspended exported-symbol iterator,
and a diagnostic hook. After the diagnostic hook raises out of the load,
disposal succeeds.

Both memory-manager configurations passed with the pristine upstream bootstrap
binary compiling the corrected compiler sources:

```sh
bin/nim-upstream c -r --mm:orc --hints:off --skipParentCfg --skipUserCfg \
  --nimcache:/bprojs/nim_vm_lab/.build/disposal-review/cache-destroy-orc \
  --out:/bprojs/nim_vm_lab/.build/disposal-review/tvmdestroy-orc \
  tests/compilerapi/tvmdestroy.nim

bin/nim-upstream c -r --mm:refc --hints:off --skipParentCfg --skipUserCfg \
  --nimcache:/bprojs/nim_vm_lab/.build/disposal-review/cache-destroy-refc \
  --out:/bprojs/nim_vm_lab/.build/disposal-review/tvmdestroy-refc \
  tests/compilerapi/tvmdestroy.nim
```

Each prints `VM storage disposal and interpreter lifetime passed`. The build
reported only existing unused-import warnings from the Nimony dependency.

## Whole-interpreter measurement: substantial residual retention

The complete repeated-lifetime workload was also measured with the corrected
sources. This is a limitation of the result: releasing the owned VM regions and
clearing the facade graph/context does **not** yet make repeated fresh compiler
instances use constant memory. The following samples were taken only after the
lifetime procedure returned and `GC_fullCollect` ran:

| Native occupied bytes | Before first lifetime | After 1 | After 12 |
| --- | ---: | ---: | ---: |
| Historical lab, ORC, no disposal | 28,368 | 10,590,176 | 126,199,248 |
| Corrected sources, ORC | 28,224 | 7,465,552 | 86,546,208 |
| Corrected sources, refc | 118,160 | 888,112 | 4,302,464 |

The corrected ORC run still retains roughly 7.1 MB per ordinary lifetime; its
RSS grew from 4,816 to 107,144 KiB. The corrected refc run retains much less but
also grows: RSS changed from 8,520 to 29,120 KiB. These memory-manager differences
are evidence that managed compiler metadata requires separate investigation.
They are not proof of a particular remaining ownership defect. None of these
numbers establishes that the process returns all memory to the operating system.

The preserved probe is
`pedro_notes/validation/2026-11-13/vm_disposal_lifetimes.nim`; compact original
output, commands, and focused regression results are in the adjacent
`vm-interpreter-disposal.json`.
Its per-lifetime body is exactly the lab's original facade workload: create an
interpreter, evaluate `var value* = newSeq[int](4096)` and a `count` routine,
assert that calling `count` returns 4096, then call `destroyInterpreter`.
It runs twelve times, drops local references and collects after each run.
The original probe ran as `facade_lifetimes.nim` from
`/bprojs/nim_vm_lab/.build/disposal-review`. The standalone measurement command,
run from that directory, was:

```sh
/bprojs/nim_repo/bin/nim-upstream c -r --mm:orc --hints:off \
  --skipParentCfg --skipUserCfg --path:/bprojs/nim_repo \
  --nimcache:cache-lifetimes --out:facade-lifetimes facade_lifetimes.nim
```

The refc comparison substitutes `--mm:refc`, `cache-lifetimes-refc`, and
`facade-lifetimes-refc`. The test and measurement distinguish the fixed raw-region
leak from the remaining managed-metadata retention instead of hiding that
retention behind zeroed VM counters.
