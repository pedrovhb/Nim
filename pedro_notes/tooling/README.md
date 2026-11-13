# Tooling and Nimble investigations

Recorded 2026-11-10. This directory covers every tooling/Nimble entry in `/bprojs/nim_agent_guides/DEFECTS.md`. Investigation and reproducer work only.

| Report | Reproduced result | Classification | Detail |
|---|---|---|---|
| NIM-DOC-SEARCH-001 | Two matching search-path files compile; the later CLI path wins in this fixture | Documentation contradiction; changing resolver semantics would be a separate proposal | [NimScript and search paths](nimscript_paths.md) |
| NIM-DOC-PATCH-001 | Relative `patchFile` in an imported helper resolves beside the outer config script | Documentation/lexical-anchor contract mismatch | [NimScript and search paths](nimscript_paths.md) |
| NIMBLE-FILE-001 | `check` and `dump` reject the same local dependency accepted by `build` | Inconsistent root-package provenance setup | [Nimble](nimble.md#local-requirements-check-and-dump) |
| NIMBLE-PATH-001 | Nested `../leaf` fails; spelling the edge from the app cwd succeeds | Missing dependency-owner base directory | [Nimble](nimble.md#nested-relative-file-requirements) |
| NIMBLE-OFFLINE-001 | A localhost registry receives a GET during `--offline build` | Missing network-policy check in index bootstrap | [Nimble](nimble.md#offline-index-bootstrap) |
| NIMBLE-DOC-PARSER-001 | `declarative`, `nimvm`, and `not-a-parser` all produce the same metadata | Obsolete ignored option plus inaccurate help/guide | [Nimble](nimble.md#ignored-parser-option) |

## Provenance and replay

Nim cases were run with both guide Nim `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` and the requested checkout `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. Both report 2.4.1. The current compiler is the source-built `/bprojs/nim_repo/bin/nim`, with its own library and installation configuration. See [compiler provenance](../compiler-build.json).

Nimble is a separate repository, not part of the Nim source checkout. Its four findings were traced and rechecked at `/bprojs/nim_agent_guides/resources/nimble`, commit `d891721ba3a81ef2fa398b6dcf0a21924f7b0c85` (0.26.2), using `/bprojs/nim_agent_guides/.build/bin/nimble` and the guide compiler. These are not claims about an untested later Nimble HEAD. They should be retested against the chosen Nimble contribution baseline before implementation.

[results.json](results.json) stores actual argv, working directories, exit status, output, and the recorded localhost request. [environment.json](environment.json) records executable hashes, version output (including Nimble's embedded source hash), compiler/library identities, and isolated config/cache settings. `repros/` contains the small independent source fixtures. Generated executables and caches live in ignored `.build/` directories. The nested requirement is restored to its failing package-relative spelling after the control run.

An early compiler executable under `pedro_notes/.build/` did not locate the normal installation config. Authoritative current results were rerun with the identical executable under `bin/nim`; the early setup log remains under `.build/early-configuration-results.json`. This matters for unqualified stdlib imports and compiler-API builds, even though these three simple path probes already gave the same answers.

Nimble subprocesses used an isolated `XDG_CONFIG_HOME` under `tooling/.build/` and a private `--nimbleDir`; they did not alter the user's package cache. The fresh-index probe deliberately replaced the official registry entry with a local HTTP fixture, then shut that server down.

