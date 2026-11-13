# VM and interop defect investigation

Investigation date: 10 November 2026. All seven assigned reports were reproduced on both the original guide baseline and the requested Nim checkout. No compiler/stdlib/manual fixes were implemented. This directory contains source analysis, reproducers, controls, exact command/output records, and proposed fix boundaries.

## Findings

| Original report | Current observed status | Analysis |
| --- | --- | --- |
| NIM-VM-API-001 | String callback rejected; integer callback accepted. Concrete comment accessors satisfy GC-safety, but indirect hook types lose it. | [Callback effects](callback_effects.md) |
| NIM-VM-GLOBAL-001 | Every direct managed-global overwrite leaks another 64 KiB; ordinary script assignment stops further growth. | [Global replacement](global_replacement.md) |
| NIM-VM-EXEC-001 | Compile-time callback ignores environment, working directory and standard input. | [Process arguments](exec_cmd_arguments.md) |
| NIM-VM-CONV-001 | Generic object literal uses string keys rejected by the VM loader; resolved-field control returns 7. | [Object literals](object_literals.md) |
| NIM-VM-FFI-001 | External cstring reads become empty; two different returned strings also compare equal. A returned pointer into VM storage works. | [FFI cstrings](ffi_cstrings.md) |
| NIM-DOC-VM-001 | Compile-time ref allocation/mutation and numeric reinterpretation work despite blanket manual prohibitions. | [Documentation contracts](documentation_contracts.md) |
| NIM-DOC-ABI-001 | Equal-size swapped fields pass optional ABI checking; documentation promises more than the size assertion implements. | [Documentation contracts](documentation_contracts.md) |

The API/effect issue has a confirmed incompatibility and a concrete repair candidate, but the public concurrency/effect contract remains a maintainer question. The two documentation findings should be corrected as documentation claims; the deliberately wrong foreign declaration is not a valid ABI contract.

## Baselines and build identities

| Role | Source revision | Executable |
| --- | --- | --- |
| Original guide | `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` | `/bprojs/nim_agent_guides/resources/nim/bin/nim` |
| Requested checkout | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` | `/bprojs/nim_repo/bin/nim` |
| Original FFI variant | Same original revision | `/bprojs/nim_agent_guides/.build/bin/nim-vm-ffi` |
| Current FFI variant | Same requested revision | `/bprojs/nim_repo/pedro_notes/vm_interop/.build/bin/nim-a6e1c7df-ffi` |

All identify as Nim 2.4.1; the commit is necessary to distinguish them. The current compiler and FFI variant were directly built for this investigation, not validated by a complete `koch boot` fixed-point cycle. Root build provenance is [../compiler-build.json](../compiler-build.json); FFI provenance is [results/ffi-build.json](results/ffi-build.json).

The FFI build reuses the existing libffi binding and native library, recording their identities. Its ignored `.build/config` symlink points to the requested checkout's `config` so the relocated executable reads normal compiler options. No dependency checkout was copied or modified.

Reproductions run on Linux x86-64, C backend, ORC and threads enabled, with explicit standard-library and compiler-source paths. Compiler API probes compile the source modules from the selected revision, rather than using the current sources with an old binary accidentally. Native C tooling comes from `/run/current-system/sw/bin`.

## Reproduce

Each JSON result contains the complete argv vector, working directory, compiler version, selected source revision, exit status, stdout and stderr. These are the exact execution records; the following common command is a convenient current-checkout form:

```sh
cd /bprojs/nim_repo
export PATH="/run/current-system/sw/bin:$PATH"
mkdir -p pedro_notes/vm_interop/.build/manual

bin/nim c -r --skipUserCfg --skipParentCfg --noNimblePath \
  --hints:off --colors:off --mm:orc --threads:on \
  --lib:/bprojs/nim_repo/lib --path:/bprojs/nim_repo \
  --nimcache:pedro_notes/vm_interop/.build/manual/cache \
  --out:pedro_notes/vm_interop/.build/manual/probe \
  pedro_notes/vm_interop/repros/global_overwrite.nim
```

Choose another source and the following mode/flags as appropriate:

| Reproducer | Mode/flags | Observed result |
| --- | --- | --- |
| `vm_callback_gcsafe.nim` | `check` | GC-safety rejection |
| Same | `check -d:integerControl` | Accepted |
| Same | `check -d:nimKochBootstrap` | Accepted; diagnostic isolation only |
| `callback_registration_boundary.nim` | `check` / `check -d:upperBoundary` | Lower API accepted / upper API rejected |
| `comment_hook_effect_control.nim` | `check` | Concrete accessors accepted with explicit GC-safety |
| `global_overwrite.nim` | `c -r` | Direct-write memory growth; script-control plateau |
| `object_to_lit.nim` | `c -r` / `c -r -d:namedFieldControl` | Host execution fails / prints 7 |
| `execcmdex_arguments.nim` | `c -r --experimental:vmopsDanger` | Compile-time/native observations differ |
| `vm_reference_and_cast.nim` | `c -r` | Compile-time ref = 42, float bits = 1065353216 |
| `complete_struct_layout.nim` | `c -r -d:checkAbi` | Nim offset 2 versus C offset 0 |
| `ffi_returned_cstring.nim` | FFI compiler, `c -r --experimental:compiletimeFFI` | Native length 25 versus VM length 0 |
| `ffi_cstring_provenance.nim` | Same FFI flags | Interior pointer works; external text disappears |
| Same | Add `-d:readExternalByte` | Direct external indexing raises invalid-address diagnostic |
| `ffi_external_equality.nim` | Same FFI flags | Compile-time equality incorrectly true |

Do not combine `-r` with `check`. Keep the FFI feature flag on the client command as well as using a capable compiler.

For baseline replay, use the baseline executable and change both `--lib` and `--path` to `/bprojs/nim_agent_guides/resources/nim/lib` and `/bprojs/nim_agent_guides/resources/nim`. Keep output/cache paths inside this investigation's `.build`.

## Evidence and limitations

[results/summary.json](results/summary.json) inventories verified outcomes. Expected compiler/runtime failures are successful reproductions, not failed investigation work. [results/provenance.json](results/provenance.json) records repro hashes and toolchain identities.

An initial relocated current compiler lacked its installation `config/nim.cfg`, causing unqualified stdlib imports to fail. Those setup attempts are isolated under `results/setup/` and do not support defect conclusions. All current findings were rerun after root installed the identical generated compiler in the normal ignored `bin/` location. The current FFI variant likewise uses a valid config prefix.

No fix was applied and no upstream issue or PR was submitted. Suggested regression matrices are explicitly proposals; only the commands in the result records were executed. This is targeted source-grounded investigation, not a full compiler test-suite or platform matrix.

## Suggested contribution units

1. Narrow preservation of comment-hook GC-safety, after the API contract is confirmed.
2. Managed-global replacement ownership, with supported value classes stated.
3. `execCmdEx` callback argument fidelity, with a deliberate environment conversion.
4. Object-literal representation interoperability, including context/cache identity.
5. Invalid-cstring diagnostics, independently reviewable from foreign-pointer support.
6. Foreign-cstring return support after ownership/extent/lifetime policy is agreed.
7. Compile-time restrictions documentation correction.
8. `completeStruct` documentation correction; any expanded ABI checking is a separate enhancement.

These units are intentionally independent of the other compiler/concept/runtime investigations. The detailed reports explain the correctness traps and scope choices behind each proposed division.

