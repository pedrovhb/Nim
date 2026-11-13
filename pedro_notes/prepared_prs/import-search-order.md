# Proposed PR: clarify first-match import search order

**Status:** prepared and committed locally; no upstream PR or push.

| Item | Value |
|---|---|
| Repository | `/bprojs/nim_repo` (`nim-lang/Nim`) |
| Branch | `docs/import-search-order` |
| Worktree | `/bprojs/nim_pr_worktrees/docs-import-search` |
| Base | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` (`devel`) |
| Commit | `3414be8ae1c4b00bed88f0401152fa77126c4722` |
| Changed file | `doc/nimc.md` |
| Diff size | 5 insertions, 5 deletions |
| Suggested target | `devel` |
| Suggested PR title | **docs: clarify first-match import search order** |

## Why this is a small, clear correction

“Search path handling” promises an ambiguity error when multiple files match, while its own example says the first matching file is used. `rawFindFile` and `rawFindFile2` return at the first match. The patch removes the contradictory ambiguity claim and preserves the existing example.

The paragraph also says “current directory” where the implementation uses the directory of the source file containing the import/include statement. The patch states that anchor for a bare name such as `x`; it does not generalize it to explicit relative paths or the special `std/` and `pkg/` prefixes. It introduces no resolver change or universal claim about the order in which command-line/configuration paths are inserted.

Source reviewed: [`compiler/options.nim::{rawFindFile,rawFindFile2,findModule}`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/options.nim), [`compiler/modulepaths.nim::checkModuleName`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/modulepaths.nim), and [`compiler/semstmts.nim::incMod`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/semstmts.nim). Includes use `checkModuleName`, which passes the statement's source file to `findModule`.

## Validation and review

All four controls used `/bprojs/nim_repo/bin/nim` and the matching current library at the base revision, invoked from `/bprojs/nim_repo`:

| Control | Observed output | Exit |
|---|---|---|
| Two matching directories, CLI `first` then `second` | `second` | 0 |
| Same directories, CLI order reversed | `first` | 0 |
| `import candidate`, with source-local and PATH candidates | `source-local` | 0 |
| `include candidate`, with source-local and PATH candidates | `source-local` | 0 |

The last two source files are in a different directory from the invocation cwd. Their [fixtures](import-search-order/local_source/) demonstrate the source-file anchor directly. The two-directory fixture is the [original investigation fixture](../tooling/repros/search_path/).

- `git diff --check` and staged diff check passed; branch worktree is clean after the commit.
- Coordinator independently reviewed the patch and confirmed both the wording and import/include controls; no blockers.
- This is a prose-only correction with existing Markdown syntax. No new upstream test, full suite, or documentation render was necessary; no such run is claimed.

Exact commands/results: [validation.json](import-search-order/validation.json). Branch metadata: [branch.json](import-search-order/branch.json). Prior investigation: [nimscript_paths.md](../tooling/nimscript_paths.md).

## Upstream overlap check

On 2026-11-10, the live `devel` commit matched the base above and the raw upstream compiler guide still contained both contradictory statements. A bounded open-PR search for `"search path"` returned #26667 (stdlib semantic artifact sharing), which is not this documentation correction. This is not an exhaustive novelty claim. [Recorded sources and results](import-search-order/upstream.json).

The local commit title includes `[skip ci]`, following the checked-in contribution guide's suggestion for documentation-only changes. The proposed PR title below omits that execution hint.

## Suggested PR description

```markdown
“Search path handling” says multiple matching files produce an ambiguity error, but the example immediately below selects the first match. The implementation also returns the first match.

Make the opening paragraph agree with the example and resolver. Clarify that a bare import/include first checks the directory of the source file containing the statement, rather than the shell's current directory.

Validation on devel (`a6e1c7df`):

- Two search directories containing the same module name compile successfully; reversing their CLI order changes which module is selected.
- Both `import` and `include` select a source-local candidate when invoked from a different directory, even with matching PATH candidates.
- Checked the shared `checkModuleName` / `findModule` path and first-match lookup helpers.
- `git diff --check` passes.

This changes documentation only; module resolution is unchanged.
```
