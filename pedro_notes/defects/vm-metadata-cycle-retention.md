# Compiler metadata cycles retain native memory under ORC

## Later integration result

This report preserves the original partial correction and its measurements.
The [continuation investigation](../validation/2026-11-14/README.md) subsequently
identified native result-overwrite ownership loss and added node-owned comments,
alongside separate collector and ownership edge-case fixes. With the corrected
native compiler and both metadata options, the fixed-array fresh-process fixture
records exactly 326,352 native occupied bytes after every lifetime from 1 through
96. The historical 44 MB residual below is not the current integrated result.
This does not broaden the original cycle-tracking option into a complete lifetime
API: raw VM disposal and the separate native ownership corrections remain needed.

## Finding

The raw VM disposal fix does not completely release a fresh embedded compiler's
managed metadata. On upstream `b27dcb4f7` plus the disposal correction, twelve
interpreter lifetimes retained 86,546,208 native occupied bytes under ORC after
explicit collection. The allocator's regions, facade graph, and VM context had
already been released/reset. This report records a separate confirmed partial
cause and the controls that bound its effect.

By default, `compiler/astdef.nim` marks `TNode`, `TScope`, `TSym`, and `TType` as `acyclic`.
Actual metadata contains cycles: a symbol's `typImpl` can refer to a type whose
`symImpl` points back, and a routine's `astImpl` can contain nodes referring to
the same symbol. ORC does not trace objects declared acyclic as cycle candidates.
The declaration therefore matters to embedded compiler ownership independently
of the VM's interpreted heap.

## Opt-in correction

Build an embedding host with `--mm:orc -d:nimCompilerCycleTracking` to let the
host cycle collector trace these four AST metadata types. A local pragma alias
preserves their existing `acyclic` annotations when the define is absent and
becomes empty when it is enabled. `TNode` remains `final` in both configurations.
The default compiler behavior, object layout, and other compiler annotations are
unchanged.

This define belongs to the native host build that compiles the compiler modules.
Passing it in `createInterpreter`'s interpreted-source defines does not enable
host collection. The host must use a memory manager capable of cycle collection;
the define does not add a collector to ARC. The existing explicit VM disposal
API is still needed for raw VM regions. This change does not clear global caches,
force collection on every destruction, or traverse and invalidate retained ASTs.

The defect fixed by this opt-in is specific: otherwise unreachable metadata
cycles excluded by the four annotations become collectible. It does not claim
to release every object retained by an embedded compiler. The complete-lifetime
measurements below preserve that distinction.

## Minimal proof

The preserved `metadata-retention/cycles.nim` creates 10,000 symbol/type pairs:

```nim
let symbol = PSym(kindImpl: skType)
let typ = PType(kind: tyObject)
symbol.typImpl = typ
typ.symImpl = symbol
```

After the creating procedure returns and `GC_fullCollect` runs, native occupied
memory is 3,360,128 bytes. A scratch `patchFile` override removing only the two
relevant `acyclic` annotations reduces the same result to 128 bytes. This probe
does not construct a VM, module graph, global decoder, or comment table.

## Complete-lifetime controls

Every lifetime creates an interpreter, loads a global sequence of 4096 integers
and an exported counting routine, calls the routine, destroys the interpreter,
drops its local references, and invokes collection. Native occupied bytes after
twelve lifetimes were:

| Host build/control | Bytes after 12 lifetimes |
| --- | ---: |
| ORC, raw VM disposal only | 86,546,208 |
| ORC, additionally reset the process-global decoder | 86,352,720 |
| ORC, trace only `TSym` and `TType` | 86,506,144 |
| ORC, trace all four `astdef` metadata types | 44,411,024 |
| ORC, actual `nimCompilerCycleTracking` source change | 44,419,504 |
| ORC, four metadata types and nine collection passes | 44,411,024 |
| ORC, four metadata types and native setjmp exceptions | 44,411,024 |
| ORC, additionally trace `ModuleGraph` and `TProcCon` | 44,420,512 |
| ORC, additionally remove the remaining compiler acyclic annotations | 44,410,160 |
| refc, original metadata annotations | 4,302,464 |
| refc, four metadata types traced | 4,318,784 |

A separate paired comment-table control measured 44,411,920 bytes with the four
AST types traced and comments retained, and 40,840,256 bytes with comments
globally cleared after each lifetime. This confirms that even the combination
does not make ORC lifetimes use constant memory. Global comment clearing is only
an isolation experiment: a retained live node loses its comment when that table
is cleared. The exact paired data is preserved in `vm-comment-retention.json`
beside this report's validation data.

The broad control includes `ConfigRef`, `LayeredIdTableObj`, the generic B-tree
node, `TStackFrame`, and `TIdent`. It adds no meaningful improvement over tracing
the four AST types in this workload. Repeating collection or selecting the
native setjmp exception backend also changes nothing.
Generated C was inspected: the overridden `TNode`, `TSym`, and `TType` descriptors
have cycle-capable flags and trace procedures for their metadata references.

Tracing the four AST types is consequently a real improvement of approximately
42 MB across these 12 lifetimes, while approximately 44 MB still remains. It must
not be presented as a complete lifetime or constant-memory fix. The smaller refc
residual is under a separate investigation of the global comment table; that
table must not be globally cleared while other interpreters or materialized nodes
can still use their comments.

## Reproduction and scope

The complete sources and measurements are preserved under
`pedro_notes/validation/2026-11-13/metadata-retention/` and in
`pedro_notes/validation/2026-11-13/vm-metadata-retention.json`. The configuration
generates individual module overrides under ignored `.build/metadata-retention`;
it does not modify the compiler checkout. Distinct variant directories prevent
an unused override file from changing relative imports in another variant.

From the repository root:

```sh
bin/nim-upstream c -r --mm:orc --hints:off --skipParentCfg --skipUserCfg \
  --nimcache:.build/metadata-cycles-base --out:.build/metadata-cycles-base-run \
  pedro_notes/validation/2026-11-13/metadata-retention/cycles.nim

bin/nim-upstream c -r --mm:orc -d:vmCycleProbe -d:vmCycleTypesOnly \
  --hints:off --skipParentCfg --skipUserCfg \
  --nimcache:.build/metadata-cycles-traced --out:.build/metadata-cycles-traced-run \
  pedro_notes/validation/2026-11-13/metadata-retention/cycles.nim
```

Use `lifetimes.nim` for the complete workload and the switch combinations in the
JSON report for each control. `vmResetProgram` is an isolation experiment, not a
safe general disposal API. None of these probes destroys retained AST objects or
changes an unrelated interpreter's graph.

## Focused regression

`tests/compilerapi/tvmmetadatacycles.nim` exercises four rounds of 10,000 combined
symbol/type/node cycles, collecting after each round and checking actual native
occupied memory. A separately retained host node keeps its integer value,
comment, and type/symbol links through every collection. The test matrix uses
`--mm:orc -d:nimCompilerCycleTracking`.

The actual flag passed this regression, printing
`Compiler metadata cycles and retained values passed`. Compiling and running the
same regression without the define fails its native-memory assertion, confirming
that the opt-in changes the tested ownership behavior and preserves the default.
A fresh native host
compiled with the flag and the canonical compiler sources also completed the
twelve-lifetime workload: 28,224 native occupied bytes initially and 44,419,504
after twelve disposals and collections. This agrees with the scratch overlay's
44,411,024 bytes and confirms both the partial improvement and remaining limit.
Exact commands and all samples are recorded in `vm-metadata-retention.json`.
