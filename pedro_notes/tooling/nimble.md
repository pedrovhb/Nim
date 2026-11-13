# Nimble findings: local dependencies, offline behavior, parser selection

## Scope and reproduction environment

All four findings were rechecked on **Nimble 0.26.2**, source `d891721ba3a81ef2fa398b6dcf0a21924f7b0c85`, at `/bprojs/nim_agent_guides/resources/nimble`. The executable is `/bprojs/nim_agent_guides/.build/bin/nimble`; the supplied compiler is guide Nim 2.4.1 `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04`. Nimble's source and contribution target are separate from `/bprojs/nim_repo`. No later Nimble HEAD is claimed tested here.

Source links below are pinned to that Nimble revision. Actual invocations and outputs are in [results.json](results.json). The fixtures are deliberately small local package graphs; they do not need registry packages.

From a shell, establish a private cache with an empty index for every experiment **except the fresh-index experiment**:

```sh
export NOTE_ROOT=/bprojs/nim_repo/pedro_notes/tooling
export NOTE_NIM=/bprojs/nim_agent_guides/resources/nim/bin/nim
export NOTE_NIMBLE=/bprojs/nim_agent_guides/.build/bin/nimble
export PATH=/bprojs/nim_agent_guides/resources/nim/bin:/run/current-system/sw/bin:$PATH
mkdir -p "$NOTE_ROOT/.build/nimble-home" "$NOTE_ROOT/.build/xdg-normal"
printf '[]\n' > "$NOTE_ROOT/.build/nimble-home/packages_official.json"
export XDG_CONFIG_HOME="$NOTE_ROOT/.build/xdg-normal"
```

The isolated config directory avoids inheriting unrelated local Nimble registry settings. The observed executable `--version` and source revision should be rechecked before an upstream contribution; do not treat a matching version string alone as proof of matching source.

## Local requirements: check and dump

**NIMBLE-FILE-001 — reproduced command-context defect.**

### Observed behavior

In `repros/local_pair/app`, `note_app.nimble` requires `file://../dep`. Run each command from that application directory:

```sh
"$NOTE_NIMBLE" --nim:"$NOTE_NIM" --nimbleDir:"$NOTE_ROOT/.build/nimble-home" --offline --noColor -y check
"$NOTE_NIMBLE" --nim:"$NOTE_NIM" --nimbleDir:"$NOTE_ROOT/.build/nimble-home" --offline --noColor -y dump --json
"$NOTE_NIMBLE" --nim:"$NOTE_NIM" --nimbleDir:"$NOTE_ROOT/.build/nimble-home" --offline --noColor -y build --nimcache:"$NOTE_ROOT/.build/file-build-cache"
./.build/note_app
```

`check` and `dump` exit 1 claiming that file requirements are allowed only at the top level or through another file requirement. The requirement is already in the command's top-level local package. `build` exits 0; the executable prints `42`.

### Source-level explanation

[`declarativeparser.nim`, `validateFileUrlRequires`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/src/nimblepkg/declarativeparser.nim) allows file requirements while `options.isFilePathDiscovering` is true; otherwise it checks whether the package's `.nimble` path is in `options.filePathPkgs`.

[`nimble.nim`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/src/nimble.nim) initializes that context through `runLocalProjectAction`, then `solvePkgs` and `loadFilePathPkgs`. `actionCheck` and `actionDump` are explicitly non-resolving actions, so they reach their metadata/validation handlers without that same root-discovery setup. In `getNimDir`, even the read of the root package precedes its eventual `solvePkgs` call. The resulting validation error is about missing traversal provenance, not an invalid filesystem edge.

### Fix considerations

Make root/local-file provenance explicit and reusable for metadata-only commands. A small shared initialization step is preferable to separately teaching `check` and `dump` exceptions. Preserve the intended restriction on remote/registry packages: globally setting `isFilePathDiscovering = true`, disabling validation, or accepting every `file://` edge would erase that policy.

`dump` also drives language tooling and has deliberately limited side effects. Calling the entire install/solver pipeline solely to populate an allow-list risks network access, package installation, or much slower editor queries. Prefer a parse/validation context that identifies the root without creating those side effects. If mutable discovery state is temporarily set, restore it on exceptions too.

**Regression coverage:** direct local root with relative and absolute edges; `check`/`dump`/`build` agreement; a transitive allowed local edge; a remote package with an otherwise forbidden file edge; feature/task requirements; metadata-only execution without unrelated downloads. The existing [`tests/tfilepathrequires.nim`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/tests/tfilepathrequires.nim) already tests remote-edge rejection and is evidence that unrestricted acceptance is the wrong fix.

**PR division:** one Nimble command-context PR. Coordinate with path rebasing below because both use discovery, but keep their semantics and regressions distinguishable.

## Nested relative file requirements

**NIMBLE-PATH-001 — reproduced owner-relative resolution defect/documentation mismatch.**

### Fixture and control

`repros/nested_paths/` contains:

- `app` requiring `file://../nested/dep`;
- `nested/dep` requiring `file://../leaf`;
- the actual leaf at `nested/leaf`.

Run from `repros/nested_paths/app`:

```sh
"$NOTE_NIMBLE" --nim:"$NOTE_NIM" --nimbleDir:"$NOTE_ROOT/.build/nimble-home" --offline --noColor -y build --nimcache:"$NOTE_ROOT/.build/nested-cache"
```

It exits 1, unable to find a Nimble file inside `../leaf`. Change only the intermediate package's requirement to `file://../nested/leaf` and repeat: build succeeds and `./.build/nested_app` prints `17`. The latter spelling is relative to the app invocation directory. The checked-in fixture has been restored to the original failing `../leaf` spelling. The successful control's exact command and output remain in `results.json`.

### Causal trace and design issue

The [reference's Local Path Dependencies section](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/nimble-guide/docs/nimble-reference.md) describes paths relative to the package directory. [`urls.nim`, `extractFilePathFromURL`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/src/nimblepkg/urls.nim) only removes the `file://` prefix. `loadFilePathPkgs(entryPkg, ...)` passes that text to `getPkgInfo` without rebasing it against `entryPkg`'s directory. [`versiondiscovery.nim`, `getPackageFromFileUrl`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/src/nimblepkg/versiondiscovery.nim) repeats the same operation; its local variable called `absPath` is not necessarily absolute.

A local fix to one loader is insufficient if later SAT/discovery/download phases reinterpret the original relative string from another cwd. The dependency edge needs an owner/base-directory identity throughout resolution, or must be normalized once at an appropriate boundary. Preserve the authored path for diagnostics and portable lock/develop files instead of indiscriminately writing machine-specific absolute paths back to metadata.

Changing the process cwd recursively is fragile: it is global state, affects error paths and nested operations, and does not solve all later resolution sites. A package-relative resolver should explicitly take a base. Keep URL recognition/parsing separate from filesystem identity; Windows drives/UNC, symlinks, `..`, spaces, duplicate spellings, and case behavior all matter. Existing `addUnique` does not by itself establish a cycle-safe traversal if recursive expansion proceeds even for an already-seen package; that is a source-inspection consideration, **not a newly reproduced cycle defect in this round**.

**Regression coverage:** at least a three-level graph with different relative edges; siblings with the same leaf basename; invocation from a different directory where supported; absolute paths; spaces; duplicate edges/cycles; stable resolution across build, setup and lock metadata. Preserve the forbidden remote-file policy from the preceding finding.

**PR division:** a distinct Nimble path-context PR. It may share a small provenance helper with the preceding fix, but should not be presented as merely changing one `joinPath` call.

## Offline index bootstrap

**NIMBLE-OFFLINE-001 — confirmed network request despite `--offline`.**

### Stronger reproduction

The original report relied on a download message and index files. This round used an HTTP registry on `127.0.0.1:45823`, serving `[]`, and counted requests. Only the fixture config pointed to it; the official remote registry entry was replaced for that subprocess.

Observed with an initially missing index:

- command: `nimble --nim:<guide compiler> --nimbleDir:<fresh cache> --offline --noColor -y build --nimcache:<private cache>`;
- cwd: the local-pair application;
- output included a forced-yes registry-download prompt and successful download;
- the HTTP server recorded exactly `GET /packages.json`;
- `packages_official.json` contained the served `[]`;
- build exited 0;
- the temporary server was shut down after observation.

The actual command, environment override, registry configuration and request are recorded under `offline_index_loopback` in [results.json](results.json).

A manual replay can serve `repros/offline_registry/packages.json` using an existing local HTTP server, for example `python3 -m http.server 45823 --bind 127.0.0.1 --directory /bprojs/nim_repo/pedro_notes/tooling/repros/offline_registry`. Use a fresh `--nimbleDir` without an index and an isolated `$XDG_CONFIG_HOME/nimble/nimble.ini`:

```ini
[PackageList]
name = "official"
url = "http://127.0.0.1:45823/packages.json"
```

Choose a free port consistently in both places. The loopback request, not the spelling of the download message, is the important observation. A cached empty index is the no-fetch control used in the other local-package runs.

### Root cause and scope

[`packageinfo.nim`, `readPackageList`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/src/nimblepkg/packageinfo.nim) calls `needsRefresh`, prompts, and calls `fetchList` without inspecting `options.offline`. `fetchList` then creates an HTTP request and sends it for URL-backed registries. [`options.nim`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/src/nimblepkg/options.nim) sets `offline` and advertises that it disables network use. The affirmative prompt flag should not nullify that separate policy.

A robust fix needs the policy at the network boundary and sensible behavior at callers. Blindly raising for every missing index could break valid all-local builds which need no registry data; returning an empty view may let those proceed. Commands that truly require absent registry data should report that fact without a request. Explicit refresh, cached/stale indexes, alternate registry URLs, proxies, and local-file registries should all have clear behavior. `fetchList` also supports copying a local list: a network prohibition is not necessarily a prohibition on that local copy.

This report proves one bootstrap path, not comprehensive enforcement or absence of other network checks. No claim of a complete Nimble network audit is made.

**Regression coverage:** a deterministic loopback server/request counter with empty cache; `--offline -y`; a valid cached index; required missing metadata; explicit refresh; URL fallback; local `path=` registry. Avoid tests that need live public Internet or infer absence of a request merely from stdout.

**PR division:** independent Nimble offline-policy PR, with central guard and command-level fixture. No need to couple it to path-resolution changes.

## Ignored parser option

**NIMBLE-DOC-PARSER-001 — confirmed no-op switch and documentation mismatch.**

[`options.nim`, `parseFlag`](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/src/nimblepkg/options.nim) handles `parser` by discarding it, with a comment that the declarative parser is always used. Help still advertises selectable `declarative|nimvm`, and the [package guide](https://github.com/nim-lang/nimble/blob/d891721ba3a81ef2fa398b6dcf0a21924f7b0c85/nimble-guide/docs/create-packages.md) describes declarative parsing as opt-in.

On `repros/local_pair/dep`, the following all exit 0 and produce byte-identical metadata JSON:

```sh
"$NOTE_NIMBLE" --nim:"$NOTE_NIM" --nimbleDir:"$NOTE_ROOT/.build/nimble-home" --offline --noColor -y --parser:declarative dump --json
"$NOTE_NIMBLE" --nim:"$NOTE_NIM" --nimbleDir:"$NOTE_ROOT/.build/nimble-home" --offline --noColor -y --parser:nimvm dump --json
"$NOTE_NIMBLE" --nim:"$NOTE_NIM" --nimbleDir:"$NOTE_ROOT/.build/nimble-home" --offline --noColor -y --parser:not-a-parser dump --json
```

These equal outputs are a control illustrating accepted values, not the sole proof that the option is inert: the switch implementation is decisive. Declarative metadata extraction can still fall back to VM parsing, and task execution can still use NimScript; those paths are separate from the advertised user-selectable parser mode.

**Fix direction:** align help and guide with actual parsing. Decide whether to retain the obsolete option as an explicitly documented compatibility no-op, deprecate it, or reject unsupported values. Do not resurrect a full user-selectable VM pipeline merely to satisfy stale wording without discussing package-side effects, fallback behavior, and maintenance scope.

**PR division:** small Nimble help/guide correction, independent of the three behavior fixes. Follow Nimble's own test conventions (`tests/tfilepathrequires.nim` uses `unittest` and its runner); Nim core's different stdlib test style is not automatically binding on Nimble.

