# Independent review: offline package-list bootstrap

**Result: no blocking findings in the final reviewed diff.** One test-isolation concern was raised and fixed before approval.

Reviewed on 2026-11-10 by the independent documentation/static-guard reviewer. Implementation ownership remained with the Nimble agent; this review changed no source or tests.

| Item | Reviewed value |
|---|---|
| Branch | `fix/offline-package-list-fetch` |
| Worktree | `/bprojs/nim_pr_worktrees/nimble-offline-registry` |
| Upstream base | `3907117d3e27a94428c316616629547416b95b53` |
| Changed file | `src/nimblepkg/packageinfo.nim` |
| Final reviewed file SHA-256 | `64c45998d0abb3ed2958e6edefb71f1c17cfe8847d83a3c3bfd480e22c2dbf95` |

## Production behavior

- `fetchList` rejects a remote list in offline mode before displaying download progress, resolving proxies, constructing an HTTP session/request, or sending anything. A configured local file still takes the existing copy path.
- `readPackageList` short-circuits the download prompt while offline and filters remote lists out of missing-index bootstrap. It can use local lists or return an empty registry, allowing an all-local build to proceed without inventing a registry dependency.
- The existing `actionDump` condition stays outermost. Dump still skips bootstrap entirely, including local copying; the earlier upstream #1920 behavior is preserved.
- Cached files continue through the existing parsing/cache path. The cache keyed by full list-file path is an upstream invariant, not an added change in this PR; the tests correctly use it to keep their separate directories independent.
- Explicit `refresh --offline` still follows `src/nimble.nim`'s existing informational no-fetch dispatch. The lower-level `download.refresh` guard is unchanged. The patch does not redesign refresh, dependency resolution, package-list policy, or public APIs.

## Regression reliability and integration

The module regression uses an ephemeral loopback port and counts actual HTTP requests. The online phase proves that the listener is usable, avoiding a false offline pass caused by an unreachable fixture. The direct `fetchList` assertion independently covers the shared network boundary. Mixed local/remote configuration and an on-disk cached list are covered separately.

The initial test inherited HTTP proxy settings, so its online control could reach a proxy rather than the loopback server. I requested scoped environment isolation. The final test captures presence and value for all four supported proxy variable spellings before removing any, then restores them on exit. Capturing first also respects case-insensitive environment names. The owner ran the final module test with all four variables deliberately pointing at a dead proxy; it passed. The recorded source hash matches the final reviewed file.

Teardown is sound: deferred `HttpServerRef.closeWait` stops acceptance, drops pending connections, and closes the listener in the pinned Chronos implementation. The temporary directory is also removed by `defer`. The fixed directory names match the adjacent existing test convention; concurrent independent invocations of this same module test should still be avoided.

The use of `unittest` in the existing `when isMainModule` section follows this repository's convention. `tests/tmoduletests.nim` discovers modules containing `unittest` and runs them as main modules, and `tests/tester.nim` imports that suite. These tests are therefore discoverable by the normal project runner.

## Evidence checked

- [regression-before.json](regression-before.json): the new regression against upstream behavior observes two HTTP requests and fails the expected rejection/no-fetch assertions.
- [regression-after-proxy.json](regression-after-proxy.json): final source passes existing and new packageinfo tests even with deliberately dead inherited proxy settings.
- [loopback-results.json](loopback-results.json): missing-index offline local build changes from one GET to zero; the online positive control still performs one GET. Offline explicit refresh, missing-package failure, cached-list reading, and dump all perform zero requests. The fixed offline build has no download prompt.
- `git diff --check` passes on the reviewed diff.

I reviewed source and the owner's exact command/output evidence. I did not rerun the full Nimble suite or claim cross-platform execution. No additional reviewer test was needed after the owner reproduced and resolved the concrete proxy-isolation concern. The wider offline implementation is outside this focused review.
