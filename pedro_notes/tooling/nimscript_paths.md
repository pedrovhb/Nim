# Search-path and NimScript path contracts

## NIM-DOC-SEARCH-001: first match, not ambiguity rejection

**Status:** reproduced on both Nim source revisions; documentation contradiction. Source and executable agree. This does not demonstrate a resolver implementation bug.

### Evidence and exact reproduction

From `/bprojs/nim_repo`:

```sh
mkdir -p pedro_notes/tooling/.build
bin/nim c -r --skipUserCfg --skipParentCfg --noNimblePath --hints:off \
  --lib:/bprojs/nim_repo/lib --mm:orc --threads:on \
  --nimcache:pedro_notes/tooling/.build/search \
  --out:pedro_notes/tooling/.build/search-bin \
  --path:pedro_notes/tooling/repros/search_path/first \
  --path:pedro_notes/tooling/repros/search_path/second \
  pedro_notes/tooling/repros/search_path/main.nim
```

Output is `second`; exit status 0. Both directories define `candidate.nim` with different `origin` constants. The baseline and current records are `search_baseline` and `search_current` in [results.json](results.json).

The current [compiler guide](../../doc/nimc.md), **Search path handling**, first promises ambiguity rejection for multiple files and then explicitly gives an example selecting the first match. [compiler/options.nim](../../compiler/options.nim), `rawFindFile`, iterates `conf.searchPaths` and returns immediately at the first existing candidate. `rawFindFile2` does likewise for lazy paths and moves a successful lazy path to the front. `findModule` separately handles a module-local path and `std/`/`pkg/` prefixes before fallback. None of this path implements a collect-all-and-reject policy.

The observed CLI insertion order is a result of this fixture, not a claim that all configuration sources or lazy package paths have identical ordering. The manual's phrase “current directory” should also be made precise: ordinary module-local resolution in `findModule` is based on the importing module's directory, not arbitrary shell cwd.

### Fix scope and risks

A small documentation PR should remove the contradictory ambiguity promise and describe first-match lookup without conflating it with ambiguous imported *symbols*. Keep the example aligned with the actual ordering. A separate, opt-in ambiguity diagnostic could be discussed if wanted, but it would be a feature with compatibility and performance implications, not the correction required by this report.

Changing resolution to reject every duplicate would affect intentional shadowing, generated modules, dependency overlays, Nimble search paths, case-fold fallback, and potentially compiler tools. Returning the first match is observable behavior; a full candidate scan also adds filesystem work. That scope is disproportionate to this documentation discrepancy.

For a future patch, keep this two-file fixture, reverse the two CLI paths, and check a module-local candidate separately. A documentation correction does not justify a broad resolver rewrite or adding a new regression suite now. A later behavioral proposal would also need `std/`, `pkg/`, explicit relative imports, and lazy-path coverage.

**Suggested division:** one narrow docs PR. It can be grouped with other compiler-guide corrections if their text is independent and the PR remains reviewable; do not mix with import-resolution implementation changes.

## NIM-DOC-PATCH-001: imported helpers inherit the outer script's anchor

**Status:** reproduced on both Nim revisions. The public documentation promises a lexical source-file anchor, while the callback implements an outer evaluated-script anchor. Which semantics upstream wants to standardize is a policy question; the discrepancy itself is concrete.

### Reproduction and control

```sh
bin/nim c -r --skipUserCfg --skipParentCfg --noNimblePath --hints:off \
  --lib:/bprojs/nim_repo/lib --mm:orc --threads:on \
  --nimcache:pedro_notes/tooling/.build/patch \
  --out:pedro_notes/tooling/.build/patch-bin \
  pedro_notes/tooling/repros/patch_file_relative/main.nim

bin/nim c -r --skipUserCfg --skipParentCfg --noNimblePath --hints:off \
  --lib:/bprojs/nim_repo/lib --mm:orc --threads:on -d:explicitPatchAnchor \
  --nimcache:pedro_notes/tooling/.build/patch-control \
  --out:pedro_notes/tooling/.build/patch-control-bin \
  pedro_notes/tooling/repros/patch_file_relative/main.nim
```

The first prints `outer script directory`; the control prints `helper directory`. Both exit 0. The only meaningful difference is passing an absolute replacement path constructed from the helper's `currentSourcePath().parentDir`. This also avoids relying on the invocation cwd.

### Causal trace

[lib/system/nimscript.nim](../../lib/system/nimscript.nim), `patchFile`, says a relative replacement belongs to the NimScript file containing the call. The call in this fixture is in `helpers/setup.nims`.

[compiler/scriptconfig.nim](../../compiler/scriptconfig.nim), `setupVM`, captures `vthisDir = scriptName.splitFile.dir`. Its `patchFile` callback appends the Nim extension, runs `pathSubs` against that captured directory when placeholders occur, or prefixes ordinary relative paths with `vthisDir`, then writes `conf.moduleOverrides`. It does not inspect the helper procedure's source location. [compiler/options.nim](../../compiler/options.nim), `patchModule`, later consumes the already-resolved path; the anchor decision was made earlier.

### Fix choices and correctness boundaries

1. **Document the current anchor.** Describe the outer config/script execution context and show the absolute helper-local form. Small runtime blast radius because behavior stays the same; directly resolves the inaccurate promise.
2. **Honor a lexical anchor.** Requires an explicit decision about the source location being used: the helper's body, a template expansion site, a caller's site, or the currently evaluated config. A callback using only its current three string arguments cannot reconstruct all of those distinctions. Thread source context through the API or a wrapper deliberately, and preserve or explicitly migrate existing outer-relative helpers.

Do not replace the anchor with `getCurrentDir()`: that would implement yet another policy and fail when invocation and project directories differ. Also account for extension insertion, `$`/`~` substitutions, absolute paths, nested imports, template/proc wrappers, OS-specific roots, and incremental configuration replay. A behavior change can silently select a different replacement module where both paths exist; that is more consequential than a clearer error message.

**Suggested division:** a documentation clarification can proceed independently. Any lexical-anchor implementation should have its own discussion and PR, with explicit compatibility treatment and focused tests. The supplied two distinct replacement modules are a useful regression pair because both alternatives exist and compile, exposing wrong selection rather than merely missing files.

