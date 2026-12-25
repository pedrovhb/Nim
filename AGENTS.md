# Pedro's maintained Nim fork

The canonical checkout is `/bprojs/nim_repo`, branch `pedro/devel`. The `upstream`
remote is `https://github.com/nim-lang/nim`; local `devel` is the clean upstream
tracking branch. Use this checkout for compiler development.
Find the original PR patches in [the preparation archive](pedro_notes/prepared_prs/README.md).
Do not create additional checkouts or worktrees for new work.

Before rebuilding Nim on Linux x86-64 or ARM64, check whether an existing compiler or a [prebuilt release](https://github.com/pedrovhb/Nim/releases/tag/pedro-nightly) covers the task.
For revision-sensitive work, look for `pedro-<full commit SHA>` and verify the archive's `REVISION` before use.
Keep the bundled compiler, sources and standard library together.
Rebuild when testing local compiler changes or when no release matches the required revision or flags.
See [installation and VM embedding](tools/pedro_release/README.md).

For local compiler changes, run `mise run build` and use `bin/nim-local` for verification.
Pass test files or category names to the same command, for example `mise run build tests/destructor/tlinear_discharge.nim compiles`.
The task runs two release stages and a smoke test, keeps logs in `build/pedro-local/`, and preserves `bin/nim`.
See [local builds](FORK.md#local-checkout) for prerequisites and scope.

## Default backend for agent development and iteration (Cranelift)

On Linux x86-64, **use the native Cranelift backend (`nim clif` / `--backend:cranelift`) as the default compile-and-run workflow during agent development, prototyping, and test iteration**.
It eliminates GCC backend bottlenecks (10x–33x faster `-d:release` codegen and 2.2x–3.5x faster cold `-d:release` builds, with optional zero-linker JIT execution) so agents spend time reasoning rather than waiting on C builds.

- **One-time setup:** Run `mise run build-cranelift` to build `tools/cranelift` and install `bin/nimclif` alongside `bin/nim` / `bin/nim-local` (the Nim compiler build itself stays Rust-free).
- **Default edit-build-test commands** (sane defaults `--mm:orc` and `--exceptions:goto` apply automatically):
  - `nim clif -r app.nim [args]` — fast native ELF64 AOT build and run
  - `nim clif --clifMode:jit app.nim [args]` — zero-linker in-memory JIT execution
  - `nim r -b:clif app.nim [args]` — compile into `$nimcache` and run
  - `nim clif -d:release -r app.nim` — optimized native iteration without GCC `-O3` compile delays
- **When to switch to `nim c`:** Use `nim c` for final pre-push/CI verification, release shipping, Testament runs, non-Linux/ARM64/WASI targets, `--mm:refc`, closure iterators, inline `asm`, or arbitrary `{.emit.}` blocks.
- See [`tools/cranelift/README.md`](tools/cranelift/README.md) and [`pedro_notes/rfc_cranelift_backend.md`](pedro_notes/rfc_cranelift_backend.md) for flags, benchmarks, and known v1 limits.

Keep one defect fix per commit. Include the implementation, focused regression,
and a document under `pedro_notes/defects/` in that commit. Record the symptom,
reproducer, expected and observed behavior, cause, change, validation, and limits.
Keep research, tooling, and integration bookkeeping in separate commits. Never
combine unrelated corrections merely because they touch the same subsystem.

Read `FORK.md` and the relevant existing investigation before changing behavior.
Before making architectural or API design decisions in Nim—not only when modifying the compiler—consult [`doc/patterns/README.md`](doc/patterns/README.md) (e.g., open `typeBoundOps` dispatch, `typeBoundOps` vtable erasure, linear typestates, freeze-on-move builders, and cross-target C/VM/JS verification).
When a recurring, non-obvious design pattern emerges from work on this fork, distill it into `doc/patterns/` rather than leaving it buried in chat or a single downstream library.
Retain source/compiler provenance; distinguish pristine-upstream failures from
patched results. Prefer Nim/NimScript for reusable project tooling. Keep generated
products in ignored build directories. Use the repository's test conventions.

Use native Astra delegates. Coordinate non-overlapping file ownership in this
shared checkout; the coordinator owns Git branch changes, staging, commits, and pushes.
Do not rewrite historical branch tips unless the user asks.

Unless the user requests otherwise, integrate completed, verified work into `pedro/devel`, push it to `origin/pedro/devel`, and verify the remote tip.
Do not leave finished work on an isolated branch or only in local commits.
If push authorization is missing, ask for it before reporting the task complete.

The guide repository's pinned source remains a historical comparison toolchain.
Do not overwrite it or unrelated in-progress guide work. The runtime lab is
`/bprojs/nim_vm_lab`; it can select this fork through `NIM_VM_SOURCE`.
