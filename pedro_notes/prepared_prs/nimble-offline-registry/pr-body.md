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
