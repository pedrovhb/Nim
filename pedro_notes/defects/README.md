# Maintained fork defect index

The maintained branch is `pedro/devel` in `/bprojs/nim_repo`. Its upstream base,
build instructions, and integration history are described in [`FORK.md`](../../FORK.md).
Each implementation correction has its own commit containing its defect note
and focused regression. Original November 10 investigation records remain under
[`prepared_prs/`](../prepared_prs/README.md) and the area reports.

## Integrated corrections

| Subject | Defect document | Original preparation |
| --- | --- | --- |
| Static inference crashes on zero inverse divisors | [Static inference](static-inference-zero-divisor.md) | `52af97631ff2` |
| VM `execCmdEx` drops working directory and stdin | [Process arguments](vm-execcmdex-strings.md) | `0b72bbb06d11` |
| Closing ARC/ORC channels skips pending-message destruction | [Channel ownership](channel-pending-destruction.md) | `c9c44e3860a8` |
| Import search documentation gives the wrong precedence | [Import search](import-search-order.md) | `3414be8ae1c4` |
| Concept specificity documentation reverses the subset relation | [Concept specificity](concept-subset-specificity.md) | `2bf03a20018d` |
| `completeStruct` documentation overstates ABI validation | [ABI documentation](complete-struct-abi.md) | `497b2ef5d414` |
| Imported native globals get a VM-owned shadow | [Imported globals](vm-imported-global-shadow.md) | Runtime VM lab overlay |
| Destroying an interpreter leaves owned VM regions allocated | [Interpreter disposal](vm-interpreter-disposal.md) | Runtime VM lab lifecycle probes |
| Large VM allocations miscount aligned capacity | [Heap accounting](vm-heap-accounting.md) | Failed-call cleanup measurements |
| Failed VM entries retain frames, call payloads and macro state | [Execution unwind](vm-execution-unwind.md) | Runtime VM lab recovery probes |
| Actual AST cycles are excluded from ORC collection | [Metadata cycle opt-in](vm-metadata-cycle-retention.md) | Repeated interpreter lifetime isolation |
| Generational pruning drops cycle candidates needed by a later full collection | [Pruned ORC candidates](orc-pruned-cycle-candidates.md) | Native collector isolation |
| Process-global comments outlive their AST nodes | [Node-owned comment opt-in](ast-comment-ownership.md) | Comment allocation and live-interpreter controls |
| Explicit return overwrites an initialized owned result | [Result replacement](return-result-overwrite.md) | Unreachable compiler AST allocation profiles |
| Partial ORC collection loses older candidate entries | [Partial collection](orc-partial-candidate-loss.md) | Collector API ownership review |
| A first-write marker ignores conditional initialization or an escaped address | [First-write ownership proof](conditional-first-write.md) | Native ownership regression expansion |
| A throwing object field loses earlier staged owners | [Constructor-field unwind](constructor-field-unwind.md) | Native exception and retry controls |
| Move-only errors misreport globals, closures, and custom `{.error.}` messages | Commit `90e3941a3` + `tests/destructor/terror_closure_moveonly.nim` | Move-only diagnostic hardening |
| `nim check` skips destructor injection and misses move-only `{.error.}` copies | Commit `675b5f4f8` + `tests/destructor/tnimcheck_moveonly.nim` | Move-only `nim check` coverage |
| `system.compiles` misses `{.error.}` on ARC/ORC `=copy`/`=dup` hooks | Commit `bdf3ff89e` + `tests/compiles/tcompiles_moveonly.nim` | Move-only `compiles(...)` coverage (NIM-Q01) |
| Constructor assignment exposes partial writes and reordered reads | [Constructor assignment](constructor-assignment.md) (`4ecdf0c17`) | Upstream #26712 and #26946 |
| Early loop lowering drops nested iterator captures (retired: fixed upstream by #26805) | [Nested iterator capture](nested-iterator-capture.md) | Retained closure and iterator work |
| Indirect closure captures are inferred after routine types escape | [Indirect closure inference](indirect-closure-inference.md) | Retained closure work |
| VM expression evaluation retains the owned result after copying it | [Expression result ownership](vm-expression-result-ownership.md) | Browser expression API validation |
| Default embedded NimScript lacks system setup and callbacks | [NimScript initialization](interpreter-nimscript-initialization.md) | Browser `std/os` investigation |
| Retained contexts lack a public expression semantic operation | [Retained expressions](retained-semantic-expressions.md) | Overloaded browser Call adapter |
| Core VM registration forces native process dependencies into embeddings | [Optional process support](vm-optional-processes.md) | Emscripten linking and VM capability controls |
| Source parsing, resolution and diagnostics require native storage | [Compiler source provider](compiler-source-provider.md) | Memory-map source-tree acceptance fixture |
| `getCustomPragmaVal` truncates grouped multi-argument custom pragmas | [Custom pragma grouped params](custom-pragma-grouped-params.md) (`f49cb758d`) | Benchmark v2 audit (NIM-Q02) |
| Static inference solves `N div 0` to `0` and crashes with `SIGFPE` on signed overflow | [Static inference overflow/div0](static-inference-div-zero-overflow.md) (`7e6e6e256`) | Benchmark v2 audit (NIM-Q08 follow-up) |
| Expression concepts retain cached layout across candidate matches | [Concept layout cache](concept-layout-cache.md) (`7989659fc`) | Benchmark v2 audit (NIM-Q06) |
| Explicit concrete generic arguments to expression concepts wrap in `typedesc` | [Explicit generic concept param](concept-explicit-generic-param.md) (`1eda719d3`) | Benchmark v2 audit (NIM-Q07) |
| Declaration concepts ignore directional mode modifiers, `sink`/`lent Self`, and effect/purity contracts | [Declaration concept contracts](concept-decl-contracts.md) (`6f38611ba`) | Benchmark v2 audit (NIM-Q05) |
| Expression concepts skip concept-local type arguments in explicit generic callees (`helper[T](...)`) | [Explicit generic concept callee](concept-explicit-generic-callee.md) (`7c0e34c30`) | Benchmark v2 audit (`expression-binding.md` #2) |
| The VM rejects closure iterators and async procedures lowered to them | [VM closure iterators](vm-closure-iterators.md) (`456e161b5`) | Runtime VM lab closure and async probes |
| Nested `compiles` can reuse a failed generic instantiation | [Generic procedure cache](compiles-proc-cache.md) (`94c6403b1`) | Upstream generic cache review |
| The VM rejects indexing through a matched expression concept | [VM concept indexing](vm-concept-indexing.md) (`063ee9765`) | Runtime VM lab sequence indexing probe |
| An unavailable destructor rejects a fully consumed local or sink parameter | [Linear value discharge](linear-discharge.md) (`a3c6622eb`) | Move-only hook diagnostics and scope cleanup |
| Composite values silently drop fields with unavailable destructors | [Composite destruction](linear-composite-destruction.md) (`31ec6e11b`) | Generated hooks, local values and shared reference allocation |
| Checked expressions can raise before a ticket is discharged | [Checked expressions](linear-checked-expressions.md) (`d1e0b3e5f`) | Builtin defects and exceptional exits |
| Direct cross-module `wasMoved` is an explicit escape hatch | [Linear value discharge](linear-discharge.md) (`029ab2423`) | Public contract and regression |
| Reassigning a discharged local reports an unavailable destructor | [Linear reassignment](linear-reassignment.md) (`d579a482e`) | Definite empty-slot proof before overwrite |
| A generated sink in a loop overwrites a live ticket | [Loop overwrite](linear-loop-overwrite.md) (`cb613a851`) | Review of the reassignment proof |
| A failing destination check is analysed after the assigned value | [Assignment order](linear-assignment-order.md) (`b4fee2be4`) | Review of exceptional exits |
| A `raises` list or a procedure value hides a Defect before discharge | [Call Defects](linear-call-defects.md) (`6d7947c4f`) | Review of exceptional exits |
| A ticket wrapped into a pending sink argument loses its obligation | [Wrapped sink argument](linear-wrapped-sink.md) (`fc808ac0b`) | Review of pending sink transfers |
| A runtime field value blocks reuse of a discharged wrapper | [Staged field](linear-staged-field.md) (`1917753f4`) | Review of the reassignment proof |
| A case object's generated sink is rejected before the overwrite proof | [Case object sink](linear-case-object-sink.md) (`f7987b5a0`) | Review of the reassignment proof |
| `nim doc` crashes on an inlined iterator's unchecked example | [Runnable examples in `compiles`](runnable-examples-compiles.md) (`7398449c8`) | Documentation CI while indexing `rst.nim` |
| VM `lent`-returning routines alias dangling callee frames | [VM `lent` getter aliasing](vm-lent-getter-aliasing.md) (`9931f8a`) | Pattern-extraction compiler audit (`vmgen.isPassByRef` parity) |
| Pending `sink` arguments and constructors leak on later exceptions | [Sink argument exception unwind](sink-arg-exception-unwind.md) (`d1619d2`) | Linear ownership & exception-unwind audit |
| Speculative `compiles(...)` and `probing` instantiations poison `typeInstCache` | [`compiles` type cache](compiles-type-cache.md) (`6b9ed8d`) | Speculative-cache audit (`tryExpr` rollback) |
| Declaration concepts ignore `of A, B` inheritance and crash on doc comments | [Declaration concept inheritance & docs](concept-decl-inherit-doc.md) (`262ba67`) | Concept composition & `doc` comment audit |
| Compiler/VM embedding builds fail on `--os:wasi` and `-d:nimNoVmProcesses` (`ProveInit`, `flock`, `threads:on`) | [WASI compiler builds](wasi-compiler-builds.md) (`67761ffb3`) | Native WASI / `nimrepl.nim` WASI build verification |
| `.forbids` effect check accepts unknown tags when `raises` is set | [Forbids unknown tags](forbids-unknown-tags.md) (`69f7f1e01`) | `nim-component` `SyncWitExport` vs `AsyncWitExport` concept contracts |
| Exhaustive `nkVarTuple` unpacking of linear tuples triggers `=destroy` on the hidden tuple temp | [Linear tuple unpacking](linear-tuple-unpack.md) (`3cf5d9a`) | Linear composition & `unwrap` ergonomics |
| `{.requiresInit.}` checks inactive branches of `case` objects and generic `Result`/`Option` wrappers | [Inactive-branch `requiresInit`](requiresinit-inactive-case-branch.md) (`bed456a`) | Generic `Res[LinearT, E]` / `Opt[LinearT]` construction |
| Declaration `concept` mismatches emit bare `type mismatch` without the failing requirement | [Declaration concept diagnostics](concept-decl-diagnostics.md) (`954d28b`) | Declaration concept usability & contract diagnostics |
| Uncalled exported procs are skipped by demand-driven DCE in `nim c`/`nim js` while `nim check` checks all concrete project routines | `tests/destructor/tnimcheck_linear_uncalled.nim` (`df87cf4`) | Documented DCE boundary & `nim check` regression |
| `nim check` fails with `not part of closure object type` or `v.kind != skField` on nested closure iterators | [Check closure-iterator `itemId` collision](check-closure-iter-idgen.md) (`2fe4a61`) | `nim_infer_turns` / `nim_turns` `{.task.}` `nim check` regression |

Use `git log --oneline -- pedro_notes/defects/<name>.md` to find the exact local
fix and subsequent validation updates. Changes that only record validation or
maintain this index are separate from behavior fixes.

## Remaining findings and boundaries

These are not all new confirmations on Nim 2.4.2. Their linked reports identify
the tested baseline and distinguish a defect from a language-policy question.

| Finding | Evidence and current boundary |
| --- | --- |
| Linear ownership analysis: Defect policy, untracked temporaries and deny-list structure | [Open considerations](linear-open-considerations.md) lists untested probes and design alternatives after the six review fixes; none is a confirmed defect |
| Native metadata ownership beyond the measured lifetime fixture | [Final ownership investigation](../validation/2026-11-14/README.md) records an exact 326,352-byte plateau across 96 lifetimes with the corrected compiler and both metadata options; it does not establish reclamation for every workload or retained host reference |
| Default process-global AST comments outlive their source nodes | [Comment ownership](ast-comment-ownership.md) provides `nimCompilerOwnedComments` for embedding hosts; the default layout remains unchanged. Global clearing is still unsafe for live comments |
| Aborting bytecode execution can skip interpreted local destructors | [Execution unwind limits](vm-execution-unwind.md); complete storage disposal remains necessary after terminal failure |
| Long-lived expression contexts retain emitted compiler metadata | [Retained expressions](retained-semantic-expressions.md); VM result payloads are released, but bytecode/constants/specializations remain cached until context disposal |
| Four `tests/compilerapi` regressions fail Testament's output comparison | [29 November refresh record](../validation/2026-11-29-upstream-refresh/README.md); compiler progress dots precede the expected line in the combined capture, while direct execution passes |
| Reentrant host callbacks refresh VM execution budgets | Runtime lab `docs/host-exchange.md`; not part of the failure-cleanup correction |
| Direct managed-global replacement loses the old payload | [Global replacement](../vm_interop/global_replacement.md); use an interpreted setter |
| Foreign cstrings without registered readable spans become empty | [Foreign cstrings](../vm_interop/ffi_cstrings.md); no arbitrary external-string ownership contract has been added |
| Generic `toLit` object fields lack the VM's resolved field symbols | [Object conversion](../vm_interop/object_literals.md); the lab's typed bridge resolves field symbols |
| Public string callbacks encounter a GC-safety effect chain | [Callback effects](../vm_interop/callback_effects.md); the abandoned two-hook attempt is preserved as research |
| VM process environment tables are still not forwarded | [Process-argument fix boundary](vm-execcmdex-strings.md) |
| Expression concept `concept var x` evaluates `sizeof(x)` as pointer size (`tyVar`) | [Layout cache](../concepts/layout-cache.md) and [receiver modes](../concepts/semantics-and-docs.md); workaround: `sizeof(typeof(x))` |
| Named constrained generic parameter `proc named[Item; Input: Reader[Item]](input: var Input): Item` loses expression-concept context | [Expression binding #3](../concepts/expression-binding.md#3-a-named-constrained-type-loses-the-associated-invocation-context); workaround: direct `Reader[Item]` parameter or fixed `Reader[int]` |
| Remaining concept design/policy boundaries and static-argument range/identity questions | [Concept status & boundaries](../concepts/README.md) (`semantics-and-docs.md`: bind-once persistence, expression refinement dispatch, inline `genericHead(...)[...]`, witness freezing, backtracking) and [static arguments](../runtime_generics/static-arguments.md) |
| Base64 leading whitespace and URI IPv6 bracket handling | Earlier Hegel reproducers in `/bprojs/hegel_nim/scratch/real_projects/stdlib_formats/`; no prepared Nim fix commit was found |
| `ensureMove(local)` inside closure iterators fails on locals lifted into `:envP` (`cannot move ':envP.<local>'`) | [Closure-iterator `:envP` `ensureMove` boundary](closure-iter-ensuremove.md) (`e55710c`); naive `isAnalysableFieldAccess` override is unsound across `yield` without a state-machine-aware DFA; use a narrow `block:` before `yield` or explicit `move(local)` |

The prepared Nimble offline-registry fix is a different repository's change and
remains outside this compiler patch series.
