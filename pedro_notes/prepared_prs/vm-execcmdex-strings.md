# Prepared PR: forward execCmdEx workingDir and input in the VM

## Branch and scope

| Item | Value |
|---|---|
| Repository / target | `/bprojs/nim_repo` (`nim-lang/Nim`), `devel` |
| Branch | `fix/vm-execcmdex-strings` |
| Worktree | `/bprojs/nim_pr_worktrees/vm-execcmdex-strings` |
| Base | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` |
| Commit | `0b72bbb06d11cb89f147cd9e0d6b477e0bb9c392` |
| Status | Committed locally; clean worktree; no upstream submission |
| Proposed title | Honor workingDir and input in VM execCmdEx |
| Production change | One call expression in `compiler/vmops.nim`, two added lines / one removed |
| Regression | `tests/compiler/tvmexeccmdex.nim`, three Testament modes |

This is a deliberately bounded repair of two dropped string arguments from [NIM-VM-EXEC-001](../vm_interop/exec_cmd_arguments.md). The native `execCmdEx` signature places `workingDir` and `input` in slots 3 and 4, but the optional VM callback forwards only slots 0 and 1 (command and options). The callback now forwards both strings through the existing `getString` accessor and named native arguments.

The environment argument in slot 2 is **not repaired in this PR**. Converting its VM `StringTableRef` representation requires a separate bridge. Its existing behavior is left untouched, with no new rejection rule and no claim of full argument parity. The patch should not close an issue reporting all three omitted arguments.

## Correctness and blast radius

The repair is inside the existing `vmopsDanger` registration gate. It delegates to the same native `osproc.execCmdEx` implementation and preserves command/options handling, result conversion, exit codes and the existing default behavior. It does not change the compiler process's cwd or environment, and does not implement a new process runner.

The changed behavior occurs when a compile-time caller supplies one of the previously ignored arguments. Input now reaches the child; the working directory now selects the child's cwd. An invalid requested directory consequently produces the native `OSError` instead of silently launching in the compiler's cwd. Empty/default string arguments still invoke the original native defaults.

The native function's large-input pipe limitation, other unsupported VM argument representations, and optional compile-time effects policy remain separate. No public procedure or documentation file is changed.

Source anchors: [`registerAdditionalOps`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/vmops.nim#L348-L360), [`osproc.execCmdEx`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/lib/pure/osproc.nim#L1547-L1555).

## Regression and validation

The new test uses the repository's self-contained compiler-test pattern. It compiles a small native helper and then compiles/runs a probe against that helper. The probe executes identical assertions at compile time and runtime. A temporary directory contains separate parent/child marker files; the helper reads the marker to identify its cwd without depending on symlink-normalized path spellings. Helper/output paths and the child directory include spaces. All temporary files are removed in `finally`.

The three modes isolate stdin, working directory, and their combination. Every mode also checks omitted and explicitly empty strings. The combined mode uses `options = {}` and a nonzero exit code of 7. This avoids dependencies on `cat`, `pwd` or a platform-specific shell command.

| Check | Baseline | Patched compiler |
|---|---|---|
| Input-only regression | Fails at the compile-time input assertion | Passes at compile time and runtime |
| Working-directory regression | Fails at the compile-time cwd assertion | Passes at compile time and runtime |
| Combined cwd/input/options/exit-code regression | Fails at the compile-time result assertion | Passes at compile time and runtime |
| Testament regression matrix | 0 passed, 3 failed | 3 passed, 0 failed |
| Existing `tests/vm/tvmopsDanger.nim` | Not rerun in this round | Pass |
| Invalid working directory | Silently ignored; compile succeeds | Reports the native `OSError` |
| Native invalid-directory control | — | Runtime catches the same `OSError` |
| Compile-time call without `vmopsDanger` | — | Still rejected (`cannot 'importc' variable at compile time; pipe`) |

Evidence: [direct matrix](vm-execcmdex-strings/regression.json), [Testament commands/results](vm-execcmdex-strings/testament.json), [error/gate controls](vm-execcmdex-strings/controls.json), and [retained control source](vm-execcmdex-strings/controls/process_error.nim).

[build.json](vm-execcmdex-strings/build.json) records the direct compiler build, source/binary hashes and reused dependency setup. The compiler was built before committing, so its embedded Git version is the base revision; the recorded changed-source and binary hashes identify the patched build. This is focused Linux x86-64 validation, not a full bootstrap, full compiler suite, or Windows/macOS execution claim. The test is written using portable Nim process/file APIs, but portability beyond the tested host remains for CI.

## Upstream and review

Live upstream `devel` was still the stated base and its callback still omitted both strings when checked on 10 November 2026. Bounded searches found the historical API/additional-ops PRs #14211 and #13813, plus open #26570 concerning restricted compile-time effects. The latter touches VM policy helpers, but its inspected diff does not repair this call's arguments. These are overlap checks, not an exhaustive novelty claim. [Search evidence](vm-execcmdex-strings/upstream.json), [related PR diff](vm-execcmdex-strings/related-pr-26570.json).

The callback-effects investigator completed an [independent source/test/evidence review](vm-execcmdex-strings/review.md), and the coordinator also reviewed the production change and test logic. Neither found a blocker. [metadata.json](vm-execcmdex-strings/metadata.json) records the committed files, hashes and clean worktree. Both staged and final whitespace checks pass. No branch push, GitHub issue, PR, or external message is part of this preparation.

## Suggested PR description

```markdown
With `--experimental:vmopsDanger`, the VM replacement for `osproc.execCmdEx`
forwards the command and options but drops `workingDir` and `input`. A compile-time
call therefore runs in the compiler's directory and gives the child empty stdin,
even when the caller supplies those arguments.

Forward the two existing string arguments to the same native `execCmdEx` call.
The registration gate, options and result conversion remain unchanged. This
also lets an invalid requested working directory produce the native error.

Add a portable native-helper/compiler test with separate stdin, cwd and combined
cases. Each case checks the same assertions at compile time and runtime; controls
cover defaults, empty strings, paths with spaces, explicit options and a nonzero
child exit code.

Validation on Linux x86-64:

- All three regression modes fail on `a6e1c7df` and pass with the patch.
- Testament runs the new matrix successfully (3/3) and the existing
  `tests/vm/tvmopsDanger.nim` test passes.
- Invalid-directory and disabled-feature controls behave as expected.
- `git diff --check` passes.

The `env` argument is still outside this change: its `StringTableRef` conversion
needs a separate repair. This PR does not claim full VM/native argument parity.
The compiler was built directly; a full bootstrap and full test suite were not run.
```
