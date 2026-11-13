# Pedro's Nim fork

This is the canonical compiler checkout for our Nim work:
`/bprojs/nim_repo`, branch **`pedro/devel`**. The remote **`upstream`** points to
[`nim-lang/Nim`](https://github.com/nim-lang/Nim). The local `devel` branch tracks
that remote and contains no local patches.

## Upstream base

On 13 November 2026 the upstream branch was fetched and fast-forwarded from
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` to
**`b27dcb4f70883978e984e427cc24b64eeb7c875f`**, tag **`v2.4.2`**.
That is 12 upstream commits. The maintained branch starts at this base and
assembles the earlier individually prepared patches with their defect documents.
The original branches remain available as historical contribution preparations.

This is a local maintained fork. No personal GitHub remote has been created and
no issue, pull request, comment, or branch has been published by this work.

## Defects and history

Each local behavior fix must occupy one commit containing its implementation,
focused regression, and a document under [`pedro_notes/defects/`](pedro_notes/defects/).
The document states the original symptom, expected behavior, source-level cause,
precise repair, executed validation, and remaining limitations. Documentation
corrections likewise remain separate by subject. Bookkeeping and lab integration
commits do not mix in compiler behavior changes.

The original November 10 research is preserved under
[`pedro_notes/`](pedro_notes/README.md), including its reproducers and raw results.
Those reports describe their stated historical baselines. The original fix
branches and commit IDs are catalogued in
[`pedro_notes/prepared_prs/README.md`](pedro_notes/prepared_prs/README.md).
Nimble's offline-index fix belongs to the separate Nimble repository and is not
part of this compiler patch series.

The runtime VM experiments live in `/bprojs/nim_vm_lab`. Their original clean
Nim 2.4.1 baseline remains available in `/bprojs/nim_agent_guides/resources/nim`.
New comparison results should record the exact source commit and host executable.

## Updating upstream

Work from this checkout. Check for unrelated changes first, then fetch and merge:

```sh
git fetch upstream --prune --tags
git switch devel
git merge --ff-only upstream/devel
git switch pedro/devel
git merge devel
```

Resolve and verify any real conflicts before committing the merge. Preserve the
individual local fix commits rather than squashing the patch series. If upstream
has independently fixed a defect, establish that with its regression and record
the upstream resolution before retiring our patch. A future upstream merge may
have its own integration commit; that does not combine unrelated fixes.

The build and validation instructions and patch index below will be completed
with the verified results of this integration.
