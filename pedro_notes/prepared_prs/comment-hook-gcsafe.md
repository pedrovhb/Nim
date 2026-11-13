# Deferred candidate: GC-safe comment hooks for VM callbacks

**Status: not a prepared PR.** The minimal two-annotation attempt did not repair the public API failure. No commit or upstream submission was made. The attempted branch `fix/comment-hook-gcsafe` and its temporary worktree are removed after preserving the evidence below.

## What was tested

The original `implementRoutine` callback using `getString` still fails on Nim `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. Its diagnostic chain ends at the indirect `nodeCommentWriter` call. [Baseline command and output](comment-hook-gcsafe/baseline-original.json).

The attempted implementation added `gcsafe` only to the two exported hook procedure types in `compiler/astdef.nim`:

```nim
var nodeCommentReader*: proc(n: PNode): string {.nimcall, gcsafe.}
var nodeCommentWriter*: proc(n: PNode; s: string) {.nimcall, gcsafe.}
```

There are exactly two in-tree assignments, in `compiler/ast.nim`, delegating to `comment` and `comment=`. Their comment table is held in the thread-local `gconfig`. The serializer has two reader call sites; `ast2nif.loadSym` has one writer call site that restores the serialized comment onto the loaded declaration AST. Those concrete adapters satisfy the tightened types without a cast.

The callback nevertheless remains rejected. After the hook types are annotated, the compiler reports another chain:

```text
loadTypeStub is not GC-safe as it calls loadTypeFromCursor
loadNode is not GC-safe as it calls loadTypeStub
loadSymFromCursor is not GC-safe as it calls loadNode
loadSym is not GC-safe as it calls loadSymFromCursor
typ → last → skipTypes → getString
```

Both baseline and hook-only checks exit 1. [Attempt command and output](comment-hook-gcsafe/hook-only-check.json).

## Why this round stops here

The extra diagnostic crosses the mutually recursive lazy-loader group: the forward declaration of `loadTypeFromCursor` is used by `loadTypeStub`, and its implementation calls both `loadTypeStub` and `loadNode`. The latter also participates in symbol loading. The observation does not yet distinguish an effect-inference limitation at that recursive boundary from a further genuinely unsafe dependency.

Completing the repair requires inspecting that group's effects and dependencies, or changing where callback argument representation is inspected. Declaring the broader loader safe solely to silence this diagnostic would exceed this round's narrow repair boundary. Weakening `implementRoutine`'s callback contract or introducing effect casts would likewise be a different change.

A partial hook-annotation PR would leave the reported `getString` failure in place, so none is proposed. The hook types are exported compiler internals; tightening them also changes which external assignments type-check. That compatibility consideration should accompany any eventual complete repair.

## Retained evidence and follow-up

- [hook-only-attempt.patch](comment-hook-gcsafe/hook-only-attempt.patch) retains the two-line candidate and two draft compiler-API test files. **The test drafts were not executed and are not validated regressions.**
- [attempt.json](comment-hook-gcsafe/attempt.json) records the attempted scope, base revision and patch digest.
- [upstream.json](comment-hook-gcsafe/upstream.json) records the live devel/hash and bounded issue/PR searches. The live hook types still lacked the annotation; no exact matching result was found, which is not an exhaustive novelty claim.

A future investigation should isolate the recursive effect boundary, establish all relevant GC-managed state ownership, and then validate public string/cstring/sink-string callbacks, continued rejection of genuinely unsafe callbacks, and a serialized comment roundtrip through lazy loading. This attempt did not build a patched compiler or run those runtime/roundtrip checks, because the small proposed repair already failed the direct public-API type-check.
