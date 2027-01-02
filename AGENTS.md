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

## Default backend for agent development and iteration (FTLC)

**Use `--cc:ftlc` as the default C/WASI compile-and-run backend during active agent iteration** (bundled as `bin/ftlc` alongside `bin/nim` in the Linux x64/arm64 release tarballs; standalone WASI/other-OS binaries come from [FTLC releases](https://github.com/rysana-os/ftlc/releases)).
Reserve the full cross-target matrix (`--mm:arc`, `--mm:orc`, `-d:release`, `nim js`, `const` VM oracle, and `--cc:gcc`/`--cc:clang` where required) for finalizing and committing changes—see [`readme.md`](readme.md), [`FORK.md`](FORK.md#faster-local-iteration), [`doc/patterns/cross-target-verification.md`](doc/patterns/cross-target-verification.md), and [`pedro_notes/ftlc_backend_benchmarks.md`](pedro_notes/ftlc_backend_benchmarks.md) for commands, benchmarks, and caveats.
Fall back to `--cc:gcc` or `--cc:clang` whenever a module links prebuilt native libraries via `{.passL: "-l<lib>".}` (FTLC builds from source and rejects `-l<prebuilt_lib>`, e.g. `-lcares`, whereas runtime `dynlib:` loading works with `--cc:ftlc`).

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
