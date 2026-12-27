# Pedro's Nim fork

This is the canonical compiler checkout for our Nim work:
`/bprojs/nim_repo`, branch **`pedro/devel`**. The remote **`upstream`** points to
[`nim-lang/Nim`](https://github.com/nim-lang/Nim). The local `devel` branch tracks
that remote and contains no local patches.

## Upstream base

On 13 November 2026 the upstream branch was fetched and fast-forwarded from
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` to
**`b27dcb4f70883978e984e427cc24b64eeb7c875f`**, tag **`v2.4.2`**.
That is 12 upstream commits. The maintained branch starts at this base and
assembles the earlier individually prepared patches with their defect documents.
The [preparation archive](pedro_notes/prepared_prs/README.md) preserves the original patches and validation records.

The initial ownership continuation checked the remote at 00:43 UTC on
14 November 2026 and still found that head. A later check at 15:24 in
America/Sao_Paulo on 14 November found two additional upstream commits. The clean
`devel` branch was fast-forwarded to **`c709609b7ed4924c5bcb8bc1e784f55485da554b`**,
then merged into `pedro/devel` as **`42ca97aa4`** without conflicts.

The incoming commits add GitHub Actions ccache support and repair incremental
linking when another nimcache overwrites the selected output program. They do
not overlap the local correction files. All individual local fix commits remain
in history. The refresh is recorded under
[`validation/2026-11-14-upstream-refresh/`](pedro_notes/validation/2026-11-14-upstream-refresh/).

On 29 November 2026 upstream had advanced 64 commits to
**`142437fc7e24ea65f8973e07811c7bc91c9a4c0d`** (Nim 2.4.3 development). The clean
`devel` branch was fast-forwarded and merged into `pedro/devel` as **`f09c55203`**.
Two files conflicted because upstream had fixed the same defects: its
nested-iterator fix (#26805) replaces the local one, and its first-write
tracking (#26725) is extended with the local cases it lacks. The refresh,
its tests and the new Nimony pin are recorded under
[`validation/2026-11-29-upstream-refresh/`](pedro_notes/validation/2026-11-29-upstream-refresh/).

On 6 December 2026 the fork merged 47 upstream commits through `afe528410` as `7ace25d32`.
Upstream's return-assignment fix passes the fork's broader ownership regression.
The [refresh record](pedro_notes/validation/2026-12-06-upstream-refresh.md) covers the resolution and verification.

On 13 December 2026 the fork merged 48 upstream commits through `e7bc11389` as `a0f4ffea7`.
The [refresh record](pedro_notes/validation/2026-12-13-upstream-refresh.md) covers the Nimble pin and the constructor conflict.
The fork maintains [constructor assignment protection](pedro_notes/defects/constructor-assignment.md) separately after upstream reverted #26728.

On 17 December 2026 the fork merged 34 upstream commits through `6e44700fb` as `e5862af5d`, bringing the compiler to Nim 2.4.5.
The [refresh record](pedro_notes/validation/2026-12-17-upstream-refresh.md) covers the `compiles` and exception handling conflicts, generic cache rollback and VM indexing tests.

The personal remote `origin` points to [pedrovhb/Nim](https://github.com/pedrovhb/Nim).
The maintained branch tracks `origin/pedro/devel`, the fork's default branch.

## Defects and history

Each local behavior fix must occupy one commit containing its implementation,
focused regression, and a document under [`pedro_notes/defects/`](pedro_notes/defects/).
The document states the original symptom, expected behavior, source-level cause,
precise repair, executed validation, and remaining limitations. Documentation
corrections likewise remain separate by subject. Bookkeeping and lab integration
commits do not mix in compiler behavior changes.

Evergreen architectural guidance for writing libraries and APIs on this fork
lives in [`doc/patterns/`](doc/patterns/README.md) (adjacent to Nim's manual,
keeping upstream `doc/*.md` files untouched). Unlike `pedro_notes/`, which
records historical compiler defects and validation receipts, `doc/patterns/`
captures reusable design patterns with verified C/VM/JS examples.

The original November 10 research is preserved under
[`pedro_notes/`](pedro_notes/README.md), including its reproducers and raw results.
Those reports describe their stated historical baselines. The original fix
branches and commit IDs are catalogued in
[`pedro_notes/prepared_prs/README.md`](pedro_notes/prepared_prs/README.md).
Nimble's offline-index fix belongs to the separate Nimble repository and is not
part of this compiler patch series.

The runtime VM experiments live in `/bprojs/nim_vm_lab`. Their original clean
Nim 2.4.1 baseline remains available in `/bprojs/nim_agent_guides/resources/nim`.
New comparison results should record the exact source commit and host executable.

## Updating upstream

Work from this checkout. Check for unrelated changes first, then fetch and merge:

```sh
git fetch upstream --prune --tags
git switch devel
git merge --ff-only upstream/devel
git switch pedro/devel
git merge devel
```

Resolve and verify any real conflicts before committing the merge. Preserve the
individual local fix commits rather than squashing the patch series. If upstream
has independently fixed a defect, establish that with its regression and record
the upstream resolution before retiring our patch. A future upstream merge may
have its own integration commit; that does not combine unrelated fixes.

## Executable and rebuilding

### NixOS

The flake's default package builds the fork, its standard library, and the matching incremental compiler helpers for `x86_64-linux`.
Run `nix build --no-link` in this checkout to build and smoke-test the installed compiler.
Run `nix run . -- --version` to try it.
The separate `nimble` output builds Nimble at the revision pinned by `koch.nim`, including its vendored dependencies.
Run `nix run .#nimble -- --version` to try the package manager.

In the NixOS flake, add the local Git input and share the host's package set:

```nix
inputs.nim-fork = {
  url = "git+file:///bprojs/nim_repo?ref=pedro/devel&shallow=1";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

Add `nim-fork` to the `outputs` argument list and include this module in the `modules` list passed to `nixosSystem` for `pc`:

```nix
({ pkgs, ... }: {
  environment.systemPackages = [
    nim-fork.packages.${pkgs.stdenv.hostPlatform.system}.default
    nim-fork.packages.${pkgs.stdenv.hostPlatform.system}.nimble
  ];
})
```

Run `nix flake lock` in the NixOS repository when adding the input.
After committing changes to the fork, run `nix flake update nim-fork` there to select the new revision.
The local Git URL requires access to this checkout when fetching the locked source.
After activation, `type -a nim` shows whether a user-installed command such as `~/.local/bin/nim` takes precedence over `/run/current-system/sw/bin/nim`.
Nimble discovers `nim` on `PATH` and has the packaged compiler as a fallback.
A project can select its own compiler through its Nimble lock file.
Use `nimble --useSystemNim build` to build with the compiler on `PATH` even when the project locks Nim.

### Linux binary releases

Pushes to `pedrovhb/Nim` on `pedro/devel` run [the Linux release workflow](.github/workflows/pedro_release.yml).
Both native builds must pass the [unpacked toolchain check](tools/pedro_release/check.sh) before publication.
Each successful push gets a `pedro-<full commit SHA>` prerelease with x86-64 and ARM64 archives and `SHA256SUMS`.
Only the current branch head updates [pedro-nightly](https://github.com/pedrovhb/Nim/releases/tag/pedro-nightly).
Use a commit release for a fixed set of assets, since the nightly files are replaced individually.

See [installation and VM embedding](tools/pedro_release/README.md) for the bundled host example and compiler options.
The workflow uses `koch boot` and `koch tools` in a fresh runner checkout.
Running `tools/pedro_release/build.sh` in a development checkout would replace `bin/nim` and update dependency checkouts.

### Local checkout

Run `mise run build` to build and smoke-test **`bin/nim-local`**.
The [NimScript task](tools/pedro_build.nims) uses `bin/nim` as its bootstrap when present and falls back to `nim` on `PATH`.
It leaves the bootstrap, your installed tools and the upstream comparison compiler `bin/nim-upstream` in place.

```sh
mise run build
bin/nim-local --version
```

Pass one or more test files or category names to build and run Testament with the same candidate.

```sh
mise run build tests/destructor/tlinear_discharge.nim tests/destructor/tlinear_leaks.nim
mise run build destructor compiles
```

The task expects a compatible Nim compiler, a native C toolchain and the `dist/checksums` and `dist/nimony` dependencies pinned by `koch.nim`.
The maintained checkout already has these dependencies.
On a fresh checkout, `nix build --no-link` builds the [Nix package](#nixos) with its own bootstrap and dependencies in the Nix store.

The first release build compiles the working tree and the second uses that compiler to rebuild itself.
Both use ORC, the checkout's `lib`, separate Nim caches, and eight parallel C compilation jobs.
The smoke test runs `nim check` and compiles and runs a small program to verify standard library discovery.
Build commands, output and test logs are in `build/pedro-local/`.
For the packaged toolchain with static libffi, use a [Linux binary release](#linux-binary-releases).

Run `mise run offline-archive` to create `nim-offline-<commit>.tar.gz` in the checkout.
The task packages the current Git commit and fetches its pinned bootstrap and tool sources.
See `OFFLINE-BUILD.md` inside the archive for the destination machine's prerequisites and build commands.

`dist/checksums` links to the guide toolchain's source, which matches the pin in
`koch.nim`. `dist/nimony` is an independent clone at `NimonyStableCommit`
(`95afaa04c950bca65dd34054e39aba68956b14ff` since the 29 November refresh); the
guide toolchain keeps the earlier Nimony revision. This build is a direct self-hosted build;
it is not a complete `koch boot` fixed-point or cross-platform CI claim.
The earlier build remains recorded in
[`compiler-build.json`](pedro_notes/validation/2026-11-13/compiler-build.json).
The continuation records its bootstrap stages and exact source/executable hashes
under [`validation/2026-11-14/`](pedro_notes/validation/2026-11-14/). Its compiler,
source commit `ca3cf214c` and SHA256
`be0bda25c1aed8a37ab63a315a647ab2e96f1ff6e269eaaed37b5a3b1e9f57b2`,
is preserved as the bootstrap for the subsequent upstream refresh; see its
[self-build receipt](pedro_notes/validation/2026-11-14/integration/compiler-build.json).

The upstream-refresh compiler reported source merge commit **`42ca97aa4`** and had
SHA256 **`1d19f339f0a5116aa1dd9a5273ddac28015315024e3c7efccc6624e3b53e6f02`**.
It was rebuilt using that already ownership-corrected compiler. The upstream
refresh changes incremental linking and CI; it does not change ownership
lowering. Its [build receipt](pedro_notes/validation/2026-11-14-upstream-refresh/integration/compiler-build.json)
records the input/output hashes and all 541 unchanged compiler/library/config
source fingerprints. The previous executable is retained as
`bin/nim-before-upstream-refresh`.

The compiler installed before the 29 November refresh was rebuilt in two stages on 16 November from
**`9d28346b085255470124593736a4c83d4d989ebc`**, including the later closure-capture
repairs and browser-embedding changes listed below. Its SHA256 is
**`243cb93e51b7fa349e12a76ac33edec0a583c5e461bbf297003c904195925147`**.
The [embedding build receipt](pedro_notes/validation/2026-11-16-embedding/compiler-build.json)
records both stages, the bootstrap hash, exact commands and unchanged source
fingerprints. The previous executable is retained as
`bin/nim-before-embedding-repairs`. No additional upstream merge was performed
for this continuation.

The compiler installed on 29 November was rebuilt in two stages from
merge commit **`f09c55203e02caa65eed75d541ca77c05087340d`**. Its SHA256 is
**`417578df8a73b6c747bfd53474b7bdde3de3cff6c82fb19878522f6dae28ae36`**. The
previous executable is retained as `bin/nim-before-2.4.3-refresh`. The
[refresh record](pedro_notes/validation/2026-11-29-upstream-refresh/README.md)
lists the stage hashes and the category and focused test results.

### Faster local iteration

#### FTLC C/WASI backend (recommended default for agent development)

For rapid agent-driven development, prototyping, and test iteration on Linux x86-64 and WASI (`wasm32`/`wasm64`), **use the FTLC backend (`--cc:ftlc`) as your default compile-and-run workflow** instead of waiting on GCC or Clang.
Nim invokes [FTLC](https://github.com/rysana-os/ftlc) in single-shot whole-program mode (`canSingleShotFtlc` in `compiler/extccomp.nim`, bypassing FTLC's redundant `-c` source serialization) with an explicit `-O0` default for debug builds (`-O3` for `-d:release`, `-Os` for `--opt:size`), automatic fallback to `-c` + link when per-file flags or `-d:ftlcSeparateCompile` are active, and automatic `__attribute__((export_name(...)))` emission on `{.exportc, dynlib.}` procs and reactor `NimMain` under `--os:wasi`.

Put `ftlc`, `ftlc-wasm32-wasi`, and `ftlc-wasm64-wasi` on `PATH`, then iterate directly:

```sh
nim r --cc:ftlc app.nim arg1 arg2                               # Fast native single-shot -O0 build & run
nim c --cc:ftlc -d:release -r app.nim                           # Fast optimized native iteration
nim c --cc:ftlc -d:ftlcCache compiler/nim.nim                   # Enable FTLC --cache for 200+ TU warm edits
nim c --cc:ftlc --os:wasi app.nim                               # WASI wasm32 command (add --cpu:wasm64 for wasm64)
nim c --cc:ftlc --os:wasi -d:wasiReactor --app:lib reactor.nim  # WASI reactor with automatic exports
```

Head-to-head parallel benchmarks on Linux x86-64 (GCC 12.2.0, Clang 14.0.6, Clang 23.1.6 / WASI SDK 35, identical `Nim 2.4.5` `--mm:orc` frontend, median of 5 runs; `n = 3` for `compiler/nim.nim`):

- **Native `-d:release`:** FTLC's C backend is **8.0x–49.7x faster** than GCC and **8.7x–30.6x faster** than Clang, cutting full cold release builds by **1.81x–3.98x** (`hello`: 846 ms vs 2,685 ms; `large_app`: 1,635 ms vs 3,756 ms; 228-TU `compiler/nim.nim`: 25.99 s vs 103.51 s GCC / 28.69 s vs 113.70 s Clang) while producing smaller binaries than GCC (`30.6 KB` vs `73.9 KB` on `hello`; `12.13 MB` vs `14.84 MB` on `compiler/nim.nim`) and running compute kernels within **1.16x of GCC `-O3`** (`102.0 ms` vs `88.3 ms`).
- **WASI (`wasm32` / `wasm64`):** FTLC's Wasm backend is **7.3x–15.7x faster** than Clang 23 + `wasm-ld`, cutting full cold release builds by **1.75x–2.02x** (`wasm_bridge.nim` reactor: 1,782 ms vs 3,125 ms) with zero manual `-Wl,--export-dynamic` flags and Wasmtime execution within **1.35x** of Clang 23 (`114.2 ms` vs `84.7 ms`).
- **Warm 1-line edits & limits:** On 5–19 TU apps Nim's own frontend dominates (`85%–95%` of total time); on 228-TU warm-edit loops, `-d:ftlcCache` recovers **19% (debug)** to **33% (release)** of warm rebuild time (`37.83 s -> 25.44 s`). Switch back to `--cc:gcc` or `--cc:clang` for shipping long-lived `bin/nim` binaries (GCC/Clang `-O3` runs 15%–38% faster on `nim` itself), peak production Wasm compute, shared `.so` / `dlopen`, zero-import `--os:wasm_browser`, `nim cpp --threads:on`, or full Linux DNS resolution.
- See [`pedro_notes/ftlc_backend_benchmarks.md`](pedro_notes/ftlc_backend_benchmarks.md) for full tables and charts.

#### Other C-backend iteration helpers

Ordinary parallel C builds launch large translation units first, including when replaying a JSON manifest.
Serial and link order are unchanged.
`nim check` avoids revisiting signatures already queued for destructor analysis.
Both changes apply automatically.

For projects with repeated source edits, try [incremental compilation](doc/ic.md) with a dedicated cache.
Keep the matching `nifler` and `nifmake` beside the compiler.

```sh
bin/nim-local c --ic:on --nimcache:build/ic-demo --out:build/ic-app tests/stdlib/t9566.nim
```

The first build pays for NIF generation.
The benefit depends on which modules consume the changed definitions.
Use a fresh classic build as a control when changing toolchains or untracked external inputs.

Two opt-in Linux experiments live in `tools/` and use Python 3.11 or later.

* [nimtest](tools/nimtest/README.md) batches compatible native tests and can keep a Nim VM ready for explicitly marked pure tests.
  Use `--serve --quiet` for repeated JSON requests, `--json` for one run and `--changed HEAD` for conservative source-based selection.
  Keep Testament for compiler regressions with custom commands or flag matrices.
* [nimfast](tools/fastbackend/README.md) caches objects across multiple versions of a native C build.
  Clang and LLD are the default.
  TinyCC requires compatible native dependencies and uses emulated TLS.
  Check the resulting program under the production toolchain before relying on it.

## One correction per commit

| Local commit | Correction | Defect document |
| --- | --- | --- |
| `05e27153f` | Guard zero inverse divisors in static inference | [Static inference](pedro_notes/defects/static-inference-zero-divisor.md) |
| `e96d0f0c9` | Forward VM process working directory and stdin | [Process arguments](pedro_notes/defects/vm-execcmdex-strings.md) |
| `d5f08fd42` | Destroy pending ARC/ORC channel messages | [Channel destruction](pedro_notes/defects/channel-pending-destruction.md) |
| `a82ab89f1` | Correct import search precedence documentation | [Import search](pedro_notes/defects/import-search-order.md) |
| `c42a620dd` | Correct concept subset specificity documentation | [Concept specificity](pedro_notes/defects/concept-subset-specificity.md) |
| `915b73def` | Clarify completeStruct ABI checks | [ABI documentation](pedro_notes/defects/complete-struct-abi.md) |
| `dd3689c4b` | Resolve imported VM globals to native storage | [Imported globals](pedro_notes/defects/vm-imported-global-shadow.md) |
| `5d1461bd6` | Dispose owned VM regions and invalidate interpreter aliases | [Interpreter disposal](pedro_notes/defects/vm-interpreter-disposal.md) |
| `e3d758c58` | Account consistently for aligned large VM allocations | [Heap accounting](pedro_notes/defects/vm-heap-accounting.md) |
| `80461a807` | Restore VM entry frames and owned values after failures | [Execution unwind](pedro_notes/defects/vm-execution-unwind.md) |
| `385e8c573` | Opt in to cycle collection for four AST metadata types | [Metadata cycles](pedro_notes/defects/vm-metadata-cycle-retention.md) |
| `68372117e` | Preserve ORC candidates deferred by generational pruning | [Pruned candidates](pedro_notes/defects/orc-pruned-cycle-candidates.md) |
| `205b9ea94` | Let embedding hosts own comments through AST nodes | [Comment ownership](pedro_notes/defects/ast-comment-ownership.md) |
| `801a11467` | Release an initialized result before explicit return replacement | [Result overwrite](pedro_notes/defects/return-result-overwrite.md) |
| `155b4a90e` | Preserve older candidates during partial ORC collection | [Partial collection](pedro_notes/defects/orc-partial-candidate-loss.md) |
| `bf8e97bab` | Retain prior-ownership history when proving a first write; since `f09c55203` an extension of upstream's #26725 tracking | [First-write inference](pedro_notes/defects/conditional-first-write.md) |
| `ca3cf214c` | Release staged constructor fields on exceptions, including setjmp | [Constructor field unwind](pedro_notes/defects/constructor-field-unwind.md) |
| `3a9e11389` | Preserve nested iterator captures during early loop lowering; retired in `f09c55203` in favor of upstream #26805, regression kept | [Nested iterator capture](pedro_notes/defects/nested-iterator-capture.md) |
| `557100b14` | Infer indirect closure captures before routine types escape | [Indirect closure inference](pedro_notes/defects/indirect-closure-inference.md) |
| `b7812be76` | Release owned VM expression results after materialization | [Expression result ownership](pedro_notes/defects/vm-expression-result-ownership.md) |
| `af32b5c21` | Initialize the complete NimScript environment for embedded interpreters | [NimScript initialization](pedro_notes/defects/interpreter-nimscript-initialization.md) |
| `e69c296b2` | Expose compiler expression checking in retained contexts | [Retained expressions](pedro_notes/defects/retained-semantic-expressions.md) |
| `ce04444a4` | Exclude process dependencies from selected VM embedding builds | [Optional process support](pedro_notes/defects/vm-optional-processes.md) |
| `9d28346b0` | Let embedding hosts supply compiler source storage | [Source provider](pedro_notes/defects/compiler-source-provider.md) |
| `90e3941a3` | Improve move-only diagnostics for globals, closures, and custom `{.error.}` hooks | Commit + `tests/destructor/terror_closure_moveonly.nim` |
| `675b5f4f8` | Run destructor injection during `nim check` for move-only diagnostics | Commit + `tests/destructor/tnimcheck_moveonly.nim` |
| `bdf3ff89e` | Check destructor and move-only hook errors inside `system.compiles` | Commit + `tests/compiles/tcompiles_moveonly.nim` |
| `4ecdf0c17` | Preserve constructor assignment reads and ownership without copying unrelated fields | [Constructor assignment](pedro_notes/defects/constructor-assignment.md) |
| `f49cb758d` | Fix `macros.getCustomPragmaVal` for grouped parameters and 1-arg compound pragmas | [Custom pragma grouped params](pedro_notes/defects/custom-pragma-grouped-params.md) |
| `7e6e6e256` | Guard zero denominators and signed overflow in static parameter inference | [Static inference overflow/div0](pedro_notes/defects/static-inference-div-zero-overflow.md) |
| `7989659fc` | Isolate per-match candidate type slots in expression concept matching | [Concept layout cache](pedro_notes/defects/concept-layout-cache.md) |
| `1eda719d3` | Bind concrete expression concept type parameters directly without extra `typedesc` | [Explicit generic concept param](pedro_notes/defects/concept-explicit-generic-param.md) |
| `6f38611ba` | Enforce directional modes, `sink`/`lent Self`, and effect/purity contracts in declaration concepts | [Declaration concept contracts](pedro_notes/defects/concept-decl-contracts.md) |
| `7c0e34c30` | Bind concept-local arguments in explicit generic callees (`helper[T](...)`) | [Explicit generic concept callee](pedro_notes/defects/concept-explicit-generic-callee.md) |
| `456e161b5` | Execute closure iterators in the VM | [VM closure iterators](pedro_notes/defects/vm-closure-iterators.md) |
| `94c6403b1` | Remove speculative generic procedures from all lookup indexes after `compiles` | [Generic procedure cache](pedro_notes/defects/compiles-proc-cache.md) |
| `063ee9765` | Index the concrete container matched by an expression concept in the VM | [VM concept indexing](pedro_notes/defects/vm-concept-indexing.md) |
| `a3c6622eb` | Accept linear values consumed on every scope exit | [Linear value discharge](pedro_notes/defects/linear-discharge.md) |
| `7398449c8` | Keep documentation examples out of lowered `compiles` probes | [Runnable examples in `nim doc`](pedro_notes/defects/runnable-examples-compiles.md) |
| `31ec6e11b` | Propagate unavailable destruction through composite hooks and reference allocation | [Composite destruction](pedro_notes/defects/linear-composite-destruction.md) |
| `d1e0b3e5f` | Track checked expression failures before linear discharge | [Checked expressions](pedro_notes/defects/linear-checked-expressions.md) |
| `029ab2423` | Document cross-module `wasMoved` as an explicit escape hatch | [Linear value discharge](pedro_notes/defects/linear-discharge.md) |
| `d579a482e` | Permit whole-local reassignment after definite discharge | [Linear reassignment](pedro_notes/defects/linear-reassignment.md) |
| `cb613a851` | Carry a generated sink's new value around loop back edges | [Loop overwrite](pedro_notes/defects/linear-loop-overwrite.md) |
| `b4fee2be4` | Analyse an assignment's destination before its value | [Assignment order](pedro_notes/defects/linear-assignment-order.md) |
| `6d7947c4f` | Keep a possible Defect on calls with exception effects and on procedure values | [Call Defects](pedro_notes/defects/linear-call-defects.md) |
| `fc808ac0b` | Track tickets wrapped into pending sink arguments | [Wrapped sink argument](pedro_notes/defects/linear-wrapped-sink.md) |
| `1917753f4` | Defer the destructor check of staged constructor fields | [Staged field](pedro_notes/defects/linear-staged-field.md) |
| `f7987b5a0` | Defer the generated sink diagnostic for case objects | [Case object sink](pedro_notes/defects/linear-case-object-sink.md) |
| `9931f8a` | Pass parameter 0 by address for VM `lent`-returning routines | [VM `lent` getter aliasing](pedro_notes/defects/vm-lent-getter-aliasing.md) |
| `d1619d2` | Stage pending `sink` arguments and constructors on exception unwind | [Sink argument exception unwind](pedro_notes/defects/sink-arg-exception-unwind.md) |
| `6b9ed8d` | Roll back speculative `typeInstCache` entries on `compiles` exit and `probing` failure | [`compiles` type cache](pedro_notes/defects/compiles-type-cache.md) |
| `262ba67` | Flatten `of A, B` inheritance and strip comments/empty nodes in declaration concepts | [Declaration concept inheritance & docs](pedro_notes/defects/concept-decl-inherit-doc.md) |
| `bf22589ce` | Add native WASI / `wasi-sdk` target support (`--os:wasi`, WASI P2 default, reactor auto-init) | Commit + `tests/compilerapi/twasi_target.nim` + [WASI pattern guide](doc/patterns/wasi-component-model.md) |
| `dbbbe83f6` | Add WASI stdlib, malloc-backed page allocator, and `wasi-libc` POSIX ABI compatibility | Commit + `tests/compilerapi/twasi_stdlib.nim` |
| `b8263a57f` | Enable non-`mmap` `std/memfiles` fallback on WASI | Commit + `tests/compilerapi/twasi_stdlib.nim` |
| `67761ffb3` | Fix compiler WASI and `-d:nimNoVmProcesses` builds (`gorgeimpl` `ProveInit`, `sharedcounters` `flock`, `compiler/nim.cfg` `threads:on`) | [WASI compiler builds](pedro_notes/defects/wasi-compiler-builds.md) |
| `37a898f73` | Add `-d:wasiStackSize:<bytes>` and `-d:wasiEmulatedGetpid` WASI linker options (`compiler/nim.cfg` enables emulated `getpid` on WASI) | Commit + `tests/compilerapi/twasi_target.nim` + [WASI pattern guide](doc/patterns/wasi-component-model.md) |
| `84bcbf4a8` | Harden `compiler/nimrepl.nim` error containment (`tsMemoryLimit`, `tsInternalError`), honest non-rollback/non-poisoning runtime errors, and `reset()` | Commit + `tests/compilerapi/tnimrepl.nim` |
| `69f7f1e01` | Reject unknown/unconstrained `tagEffects` against `.forbids` when `raises` is specified (`compiler/types.nim`) | [Forbids unknown tags](pedro_notes/defects/forbids-unknown-tags.md) |

The first six commits preserve the earlier prepared changes, each with a focused
defect note. `047bd0a72` separately preserves the original research and establishes
fork conventions. Subsequent validation/index commits contain no bundled
implementation correction. The [full defect index](pedro_notes/defects/README.md)
also records open findings.

## Validation and supported scope

The initial 13 November integration rechecked the three earlier implementation defects
against pristine Nim 2.4.2 and the maintained compiler/library. It also reran
channel C/C++ × ARC/ORC ownership checks, the GC-safety regression, selected
existing channel tests, and the three documentation controls. The corrected
manual renders. The [integration validation report](pedro_notes/validation/2026-11-13/prepared-fixes.md)
distinguishes the clean compiler, patched library, and integrated compiler runs.

Five affected upstream Testament categories passed with **354 passes, zero
failures, and two declared skips**: compiler API 7, static types 26, concepts 56,
macros 118, VM 147. This category run used the recorded intermediate compiler;
the strengthened final boxed-value regression and the allocator accounting
correction have separate focused validation. See the exact receipts rather than
treating all measurements as if they used one unchanging binary.

The ownership continuation's rebuilt compiler (`ca3cf214c`, before the upstream
refresh) passed the full ARC Testament category:
**186 passed, zero failed, zero skipped**. This includes the new ownership and
ORC candidate regressions, both exception backends where declared, and the
existing Valgrind, stress-collection, move, cursor, asynchronous and C++ controls.
Its [exact category receipt](pedro_notes/validation/2026-11-14/integration/testament-arc.json)
records the final compiler hash and unchanged source fingerprints.

The later upstream refresh rebuilt the canonical compiler and passed all three
affected focused tests: `tests/compiler/ticprojectconfig.nim`,
`tests/ic/tmeta_smoke.nim`, and `tests/ic/tconfig_invalidation.nim`. It also reran
the maintained lab workflow with ten session passes, three disposal-control
passes, and passing generated-bridge assertions. These are new results on
`42ca97aa4`; the 186-test ARC result above was not rerun. Exact commands, pinned
Nimony helper builds, updated Testament, and logs are in the
[refresh report](pedro_notes/validation/2026-11-14-upstream-refresh/README.md).

New ownership regressions cover plain and libffi imported globals, allocator
size classes, ORC/refc interpreter disposal, ORC/refc execution failure cleanup,
partial argument conversion, large boxed arguments/results, native callback
reentry, macro handles, and continuation after an interactive diagnostic.

For runtime embedding, use explicit disposal after the host is finished with an
interpreter. Disposal frees owned VM storage and leaves borrowed host memory
alone. It does not execute interpreted global destructor hooks. The entry-unwind
fix reclaims call-boundary values and restores frames; arbitrary interrupted
locals, retained exceptions, and cyclic VM references still have the documented
limits. Compiler metadata retention is measured separately from VM regions.

Embedding hosts should use the corrected native compiler with
`--mm:orc -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments`. The first
option removes the acyclic assumption from four compiler metadata types; the
second makes comment storage follow its owning node. Retained nodes and other
live interpreters keep their comments. Both options belong to the native host
build, not merely to interpreted-source defines. The normal compiler keeps its
original AST annotations and comment layout unless opted in.

The fresh-process, fixed-array lifetime fixture now records **326,352 native
occupied bytes after every lifetime from 1 through 96**. The matched earlier
build, which already had disposal and AST cycle tracking, recorded 44,415,232
bytes at lifetime 12 and 88,543,712 at lifetime 24. The final run keeps normal ORC
generations enabled. These are occupied-byte measurements with full collection
after each disposal, not RSS or a guarantee about every source program. The
[continuation report](pedro_notes/validation/2026-11-14/README.md) explains the
separate return-ownership, comment, collector, and exception-cleanup causes.
The upstream-refresh compiler reproduced the exact same 96-lifetime plateau
with the unchanged fixture and identical native host executable. Its new
[summary](pedro_notes/validation/2026-11-14-upstream-refresh/integration/final-summary.json)
and [build/run receipt](pedro_notes/validation/2026-11-14-upstream-refresh/integration/final-build.json)
record the current compiler and complete source comparison.

The 29 November refresh to upstream `142437fc7` passed the `arc` (193), `closure`
(37), `iter` (103), `destructor` (12), `init` (15) and `statictypes` (26) Testament
categories with zero failures. It did not rerun the lab workflow or the
96-lifetime measurement. Four `tests/compilerapi` files pass when executed
directly but fail Testament's output comparison because of compiler progress
dots; the [refresh record](pedro_notes/validation/2026-11-29-upstream-refresh/README.md)
has the details.

On 15 December 2026, after integrating the six stdlib, static-inference, and
concept fixes (`f49cb758d` through `7c0e34c30`), a 3-stage self-hosted release
rebuild (`-d:release --mm:orc`) reached bit-identical stage 2 and stage 3
binaries (`cmp` exit 0) and passed Testament on the C target across `concepts`
(58 passed, 0 failed, 4 skipped), `tconcept_layout_cache` on C++ (1 passed, 0
failed, 1 skipped), `statictypes` (24 passed, 0 failed, 3 skipped), `pragmas`
(50 passed, 0 failed, 1 skipped), `compiles` (6 passed, 0 failed), `destructor`
(`--valgrind:off`: 120 passed, 0 failed, 7 skipped), `tgenast` (2 passed), and
`tmacros` (2 passed). On `arc` (`--valgrind:off`), 198 passed and 12 skipped,
with the only 2 failures both being `tasyncorc.nim` failing to bind hardcoded
port 8080 (`Address already in use`) in the container environment.

On 23 December 2026, after integrating the four bounded compiler fixes
(`9931f8a` through `262ba67`), a 2-stage self-hosted release rebuild
(`tools/pedro_build.nims` -> `bin/nim-local`) passed the smoke check and
Testament across `compiles` (8 passed, 0 failed), `vm` (165 passed, 0 failed),
`lent` (15 passed, 0 failed), `concepts` (63 passed, 0 failed, 1 declared skip
`tswizzle.nim`), and `destructor` (`--valgrind:off`: 167 passed, 0 failed).
On `arc` (`--valgrind:off`), 211 passed with the only 2 failures both being
`tasyncorc.nim` failing to bind hardcoded port 8080 (`Address already in use`)
in the container environment.

Later on 23 December 2026, after adding native WASI / `wasi-sdk` Component Model
support and WASI stdlib/compiler fixes (`bf22589ce` through `5e1cf2359`), a
2-stage self-hosted release rebuild (`tools/pedro_build.nims` -> `bin/nim-local`)
passed the native smoke check and Testament on the C target across
`twasi_target.nim` (1/1), `twasi_stdlib.nim` (1/1), `twasi_compiler_build.nim`
(1/1), `tvmmem_wasm32_and_limits.nim` (4/4), `tos.nim` (2/2), `ttimes.nim`
(3/3 C), `tmonotimes.nim` (2/2 C), `tsysrand.nim` (4/4 C), `tmemfiles1.nim`
(1/1), `tmemfiles2.nim` (2/2), `tposixscalars.nim` (4/4), `compiles` (8/8),
`vm` (157/157 C), and `destructor` (`--valgrind:off`: 157/157 C), plus direct
execution of `tnimrepl.nim` (`--mm:orc`) and `tnimeval_processes.nim` (both
default and `-d:nimNoVmProcesses`). Note: `js` matrix entries were skipped/unavailable
(`node` absent in the test container) and `tposix.nim` hit gVisor's unimplemented
POSIX `mq_send`. End-to-end WASI verification with `wasi-sdk-35`, `wit-bindgen`
0.64.1, `wasm-tools` 1.264.0 (`validate --features all`), and `wasmtime` 52.0.1
passed across WASI CLI stdlib builds (default ORC P2, `-d:useMalloc` P2,
`-d:wasiPreview1`, and `std/memfiles`), a composed Nim WIT reactor + command
component (records, lists, strings, `result`, linear `resource` with ORC
destructor verified via both direct `wasm-component-ld` and `-d:wasiCoreModule` +
`wasm-tools component new`), and a live multi-turn `compiler/nimrepl.nim`
`ReplSession` running inside `wasmtime`.

Follow-up WASI ergonomics and `nimrepl` hardening (`37a898f73` and `84bcbf4a8`)
were verified with a fresh 2-stage self-hosted rebuild (`bin/nim-local`):
Testament passed `twasi_target.nim` (1/1), `twasi_stdlib.nim` (1/1), and
`twasi_compiler_build.nim` (1/1); direct runs of `tnimrepl.nim` passed under
both `--mm:orc` and `--mm:refc` (covering partial-mutation runtime errors,
runtime and compile-time `VmMemLimitError` -> `tsMemoryLimit`, host `Defect` ->
`tsInternalError`, and `reset()`); and `compiler/nimrepl.nim` built and
validated cleanly on `--os:wasi` using `-d:wasiStackSize:4194304` with zero raw
`--passL` flags. The `.forbids` unknown-tags fix (`69f7f1e01`) was verified with a fresh 2-stage rebuild (`bin/nim-local`) across Testament `effects` (58/58 C) and `concepts` (60/60 C/C++, 1 declared skip).

Cooperative VM step budgets, session symbol introspection, and embedded
interpreter cleanup (`abcd31feb`, `b115d8026`, and `41500881d`) added per-turn
cooperative instruction limits (`maxSteps` / `VmStepLimitError` /
`TurnStatus.tsStepLimit` / `stepsExecuted` with honest non-poisoning unwind),
built-in session introspection (`ReplSymbolInfo`, `listSymbols`,
`inspectSymbol` with bounded formatting and effect summaries), and suppression
of CLI `hintProcessing` progress dots inside `nimeval.createInterpreter`.
Verified via a fresh 2-stage self-hosted release rebuild (`bin/nim-local`) and
Testament across `tnimrepl.nim` (2/2: `--mm:orc`, `--mm:refc`),
`tvm_step_limit.nim` (2/2: `--mm:orc`, `--mm:refc`),
`tvmmem_wasm32_and_limits.nim` (4/4), `tcompilerapi.nim` (1/1), and
`twasi_target.nim` (1/1).

REPL stdlib pre-warming, runtime reconfiguration, and fast sound `reset()`
(`8d66dec4f`) added `clearDepsFrom` and `resetMainModule` in
`compiler/modulegraphs.nim`, plus `preloadModules` / `warmModules` /
`preloadedModules`, runtime `setSourceProvider` / `addSearchPath` /
`clearRoutines`, fast `reset()` (reusing compiled `system` and preloaded stdlib
modules while fully resetting user bindings, non-preloaded VFS modules,
macrocache, and VM heap to `bytesInUse == 0`), and explicit `fullReset()` in
`compiler/nimrepl.nim`. Verified via a fresh 2-stage self-hosted release
rebuild (`bin/nim-local`) and focused regressions across `tnimrepl.nim`
(`--mm:orc`, `--mm:orc -d:nimNoVmProcesses`, and `--mm:refc`),
`tvm_step_limit.nim`, `tvmmem_wasm32_and_limits.nim`, `twasi_target.nim`, and
`tcompilerapi.nim`.

First-class FTLC C/WASI backend support (`--cc:ftlc` for native Linux x86-64 and
WASI `wasm32`/`wasm64` command and reactor builds) was implemented across
`compiler/{options,extccomp,cbuilderdecls,ccgtypes,cgen}.nim`, `config/nim.cfg`,
`lib/{std/syncio,std/sysatomics,pure/endians,pure/hashes,system/countbits_impl}.nim`,
and `tests/misc/tftlc_backend.nim`. Verified via zero-flag debug (`-O0`) and
release (`-O3`) `compiler/nim.nim` self-hosting, 28/28 native + WASI +
`nim_webgpu_spike` end-to-end checks, 3/3 existing WASI compiler tests,
`tests/misc/tftlc_backend.nim` (both with `ftlc` on `PATH` and in GCC fallback
mode), and a two-wave parallel head-to-head benchmark suite against GCC 12.2.0,
Clang 14.0.6, Clang 23.1.6 (WASI SDK 35), and Cranelift (which was subsequently
reverted in favor of `--cc:ftlc`).

## Runtime lab

The maintained-fork workflow is:

```sh
cd /bprojs/nim_vm_lab
/bprojs/nim_repo/bin/nim --skipUserCfg fork
.build/fork/vm_lab session examples/live_policy.nim
.build/fork/vm_lab repl
```

The task selects this source tree and matching stdlib, builds native runtime
hosts with `-d:nimCompilerCycleTracking -d:nimCompilerOwnedComments`, and records fresh results under
`results/fork/`. It exercises incremental source, policy replacement, disposal,
and a generated typed bridge (`bindVm`) for copied scalar/sequence/tuple/object
values. The bridge rejects unsupported signatures before invoking script code;
its detailed contract is in the lab's `docs/typed-bridge.md`. The original experiment
results remain historical evidence for the pinned Nim 2.4.1 baseline. The native
host accepts new source at runtime; the compiler binary is used to build that
host, not for each subsequent script submission.
