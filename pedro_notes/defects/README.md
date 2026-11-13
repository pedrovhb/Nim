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

Use `git log --oneline -- pedro_notes/defects/<name>.md` to find the exact local
fix and subsequent validation updates. Changes that only record validation or
maintain this index are separate from behavior fixes.

## Remaining findings and boundaries

These are not all new confirmations on Nim 2.4.2. Their linked reports identify
the tested baseline and distinguish a defect from a language-policy question.

| Finding | Evidence and current boundary |
| --- | --- |
| Managed compiler metadata can outlive a destroyed interpreter | [Metadata cycles](vm-metadata-cycle-retention.md); disposal and the four-type cycle-tracking option improve retention but do not give constant-memory repeated lifetimes |
| Process-global AST comments outlive their source nodes | [Comment retention](ast-comment-retention.md); global clearing invalidates live comments and remains only an isolation control |
| Aborting bytecode execution can skip interpreted local destructors | [Execution unwind limits](vm-execution-unwind.md); complete storage disposal remains necessary after terminal failure |
| Reentrant host callbacks refresh VM execution budgets | Runtime lab `docs/host-exchange.md`; not part of the failure-cleanup correction |
| Direct managed-global replacement loses the old payload | [Global replacement](../vm_interop/global_replacement.md); use an interpreted setter |
| Foreign cstrings without registered readable spans become empty | [Foreign cstrings](../vm_interop/ffi_cstrings.md); no arbitrary external-string ownership contract has been added |
| Generic `toLit` object fields lack the VM's resolved field symbols | [Object conversion](../vm_interop/object_literals.md); the lab's typed bridge resolves field symbols |
| Public string callbacks encounter a GC-safety effect chain | [Callback effects](../vm_interop/callback_effects.md); the abandoned two-hook attempt is preserved as research |
| VM process environment tables are still not forwarded | [Process-argument fix boundary](vm-execcmdex-strings.md) |
| Concept/static argument issues with representation or policy implications | [Original division plan](../PR_PLAN.md) and [concept investigations](../concepts/README.md) |
| Base64 leading whitespace and URI IPv6 bracket handling | Earlier Hegel reproducers in `/bprojs/hegel_nim/scratch/real_projects/stdlib_formats/`; no prepared Nim fix commit was found |

The prepared Nimble offline-registry fix is a different repository's change and
remains outside this compiler patch series.
