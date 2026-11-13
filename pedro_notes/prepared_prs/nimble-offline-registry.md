# Prepared PR: offline package-list bootstrap

## Branch and patch

- **Repository:** `/bprojs/nim_agent_guides/resources/nimble` ([upstream](https://github.com/nim-lang/nimble)). This is a Nimble PR, separate from the Nim compiler repository.
- **Branch:** `fix/offline-package-list-fetch`.
- **Worktree:** `/bprojs/nim_pr_worktrees/nimble-offline-registry`.
- **Base / target:** current upstream `master`, `3907117d3e27a94428c316616629547416b95b53` ([base commit](https://github.com/nim-lang/nimble/commit/3907117d3e27a94428c316616629547416b95b53)), checked on 10 November 2026.
- **Commit:** `b999dc5694c548eafae47d2a43b9379285680d76` — `Respect offline mode when bootstrapping package lists`.
- **Changed file:** `src/nimblepkg/packageinfo.nim`; a small guard/filter change plus two regressions in its existing module-test block. The commit has 88 insertions and 2 deletions; most additions are regression setup and assertions.
- **State:** committed locally, clean worktree, independently reviewed. No push, upstream PR, issue, comment, or maintainer message was sent. The canonical Nimble checkout stays at `d891721ba3a81ef2fa398b6dcf0a21924f7b0c85`; its two existing untracked fixture logs are untouched.

## Why this is a suitable first fix

`--offline` is documented as disabling network use. On current upstream, an all-local build with an empty Nimble cache still bootstraps the remote registry when `-y` accepts the download prompt. A loopback registry recorded one real GET. This is a flag-contract violation with a localized repair; it requires no compiler work or resolver policy change.

The patch repairs both levels of the same operation. Automatic offline reads skip remote lists, avoid the download prompt, and may copy local-file lists. A direct call to `fetchList` with remote URLs rejects offline operation before proxy lookup, DNS, session construction, or HTTP I/O. Already cached metadata stays available; absent remote metadata follows the existing empty-list/not-found paths, so an all-local build can proceed. The current `actionDump` guard remains in place, and explicit `refresh --offline` retains its existing cache-only dispatch.

The public source was rechecked before branching. Upstream had added a dump-specific guard since the previous investigation, but the offline bootstrap path was still exposed. Bounded issue searches found the already merged offline-refresh work (#1875), not an exact open duplicate; this is not a claim of an exhaustive issue search.

## Validation

| Check | Result |
|---|---|
| Unchanged upstream CLI, fresh cache, offline local build | Succeeds but sends **1 GET** and writes the remote index |
| New module regression on upstream behavior | Fails; bootstrap and direct fetch send **2 HTTP requests** |
| Fixed CLI, same local build with a fresh cache | Succeeds, **0 GETs**, no remote index, no download prompt |
| Fixed online control | **1 GET**, index downloaded, build succeeds |
| Fixed explicit offline refresh | Succeeds, **0 GETs**, reports cache-only behavior |
| Fixed missing-package install offline | Normal package-not-found failure, **0 GETs** |
| Fixed cached listing / dump | Succeed, **0 GETs**; dump creates no index |
| Existing plus new packageinfo module tests | **4 pass**, including local-file/mixed-list/cached-list behavior and positive online control |
| Same module tests with all four proxy env variables set to an unreachable proxy | **4 pass** after test-local proxy isolation; original unset/empty/value state is restored |
| Existing `tests/toffline.nim` suite | **4 pass** |
| Whitespace and final worktree checks | Clean |

Exact commands, outputs and source identities are in [the evidence directory](nimble-offline-registry/). Key records: [baseline regression](nimble-offline-registry/regression-before.json), [final proxy-isolated regression](nimble-offline-registry/regression-after-proxy.json), [existing offline suite](nimble-offline-registry/existing-offline-suite.json), [CLI requests](nimble-offline-registry/loopback-results.json), [commit](nimble-offline-registry/commit.json), and [environment](nimble-offline-registry/environment.json).

The in-module HTTP fixture uses an ephemeral loopback port, counts requests, proves the server works with an online request, and closes it on exit. The separate Python loopback server is stopped; [cleanup evidence](nimble-offline-registry/server-cleanup.json) records its terminated thread. Pinned existing vendor sources were reused through an ignored `nimble.paths` file; no submodule checkout or copied project was introduced.

This is focused Linux validation, not the full cross-platform Nimble suite or a complete audit of every network path. The separate online CLI control emitted an unrelated release-discovery warning before its successful loopback registry fetch; only registry requests were counted. The committed module regression is self-contained and needs no public server.

## Review and correctness boundaries

Independent review confirmed that the guard precedes network setup, offline reads short-circuit the prompt, mixed local/remote lists remain usable, dump/refresh semantics are unchanged, and HTTP cleanup is complete. The reviewer identified inherited proxies as a source of non-determinism in the positive control; the test now clears and restores them, and a deliberate dead-proxy run passes.

The blast radius is package-list loading only. No changes to SAT/PubGrub solving, relative file dependencies, installed package identity, compiler selection or parser policy are included. The missing remote list remains an empty view during offline reads; commands needing unavailable package metadata fail through the existing error path. This should be one PR.

## Suggested PR title

Respect --offline when bootstrapping package lists

## Suggested PR description

With a fresh Nimble directory, reading the package list can prompt for a download and fetch it even with `--offline -y`. This also happens while building a project whose dependencies are all local.

Skip URL-backed lists during offline bootstrap, while keeping cached lists and configured local-file lists usable. Guard `fetchList` itself before it creates a network request. The existing `dump` and explicit offline `refresh` behavior is preserved.

The packageinfo module regressions use an ephemeral loopback HTTP server to check that offline bootstrap and direct fetches make no requests; an online control verifies that downloads still work. They also cover cached lists and mixed local/remote configuration. Proxy settings are restored after the loopback test.

Validation on Linux x86-64 with Nim 2.4.1:

- New network regression fails before the change: two HTTP requests occur.
- All four packageinfo module tests pass after the change, including with an inherited unreachable proxy.
- All four existing `tests/toffline.nim` tests pass.
- A fresh-cache `--offline -y build` with a local dependency changes from one registry request to zero and still succeeds. Cached listing, missing-package rejection, `dump`, and explicit offline `refresh` retain their expected outcomes.
- `git diff --check` passes.

No resolver or dependency-path behavior is changed.
