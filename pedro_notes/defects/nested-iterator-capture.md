# Nested iterator loops can bypass capture lifting

## Status: retired in favor of the upstream fix

Upstream fixed this defect independently in `220ab6e67fe9187f02dd04143d76d29f7cc48254` (nim-lang/Nim #26805, PR #26820).
The 29 November 2026 upstream merge resolved the `liftForLoop` conflict by taking upstream's code; the local hunks from `3a9e11389` are no longer part of `compiler/lambdalifting.nim`.

Upstream defers closure creation to `liftCapturedVars` only when the nested iterator is used from a routine other than its owner (`op.sym.skipGenericOwner != owner`).
The local repair deferred it for every nested iterator.
Before the merge, a compiler built from clean upstream `142437fc7e24ea65f8973e07811c7bc91c9a4c0d` passed all six combinations of [`tests/iter/tnestediteratorcapture.nim`](../../tests/iter/tnestediteratorcapture.nim) (C/C++ × ORC/ARC/refc), and the maintained compiler with the local repair passed upstream's `tests/closure/t26805.nim`.
The merged compiler passes both.
The local regression stays in the tree as additional coverage.
See the [refresh record](../validation/2026-11-29-upstream-refresh/README.md).

The remainder of this document describes the original local repair and its validation.

## Symptom and reproducer

A nested iterator that captures an enclosing parameter can generate C containing an undeclared parameter when called by another nested closure iterator.
The regression is [`tests/iter/tnestediteratorcapture.nim`](../../tests/iter/tnestediteratorcapture.nim).
Its essential structure is:

```nim
proc makeFactory(limit: int): auto =
  iterator numbers(): int =
    for x in 1 .. limit: yield x
  proc factory(): auto {.closure.} =
    iterator produce(): int {.closure.} =
      for x in numbers(): yield x
    produce
  factory
```

The factory must retain `limit` after `makeFactory` returns.
Each invocation must create a fresh traversal; factories created with different limits must retain their own environments.
Although `numbers` has no explicit calling convention, semantic capture analysis promotes it to a closure iterator (`semCaptureSym` and `semRoutineBodyUnit`).
The repair preserves this existing behavior.

The pristine upstream compiler executable at Nim 2.4.2 commit `b27dcb4f70883978e984e427cc24b64eeb7c875f` emits C referring to undeclared `limit_p0` inside `numbers`.
The maintained executable at `42ca97aa424151446aeb1e7b0d96fc6627613692` reproduces that failure.
The unmodified guide toolchain at Nim 2.4.1 commit `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04`, using its own library, instead reports `internal error: expr: var not init limit_...` on the complete regression.

## Cause and change

`transformBody` partially transforms nested routines before the enclosing routine's capture pass finishes.
During this early transformation, `liftForLoop` used the statically named iterator path to allocate an environment and construct an `nkClosure` with a non-nil environment.
The later detection pass found `limit` and added the appropriate environment fields.
However, `liftCapturedVars` treats a closure with an existing non-nil environment as complete: it does not revisit the iterator body or rebuild that closure's environment link.
The generated body consequently retained a raw outer parameter reference, and the prematurely allocated iterator environment lacked its initialized up-reference.

`liftForLoop` now evaluates a nested iterator symbol into a closure temporary once before the loop.
This retains the symbol for the enclosing capture pass, which rewrites the iterator body and creates the environment and up-reference together.
Loop calls and completion checks use that same temporary, preserving iterator state throughout the loop.
Top-level statically named iterators retain their existing lowering.

## Validation and provenance

Validation ran on Linux x86-64 on 15 November 2026.
The source base was clean `pedro/devel` commit `529d06e4c02d2a4359a9c48ec6d5ef62ca203f8f`.
The compiler change for this defect consists only of the `liftForLoop` hunks in `compiler/lambdalifting.nim`.
The separate [indirect capture inference repair](indirect-closure-inference.md) was added afterward.

Executable SHA256 values:

| Executable | SHA256 |
| --- | --- |
| `bin/nim-upstream` (pristine upstream compiler source) | `7ba391fc67db32f63bb213a3b42c298f5d56b51879b8ade46bfd0c8d8908f4b1` |
| `bin/nim` (maintained bootstrap) | `1d19f339f0a5116aa1dd9a5273ddac28015315024e3c7efccc6624e3b53e6f02` |
| `bin/nim-iterator-capture-first` (this repair only) | `c8028bd4560ff574b6944e62ac0774ff1490394362963ae73ceba1af7990ef86` |
| `bin/nim-iterator-capture` (both final repairs) | `bd2a6fde09deae198892e642837fb1884ddc01b67b045d6d521c631d6ac2dfb1` |

The 2.4.2 upstream executable used this checkout's maintained library/configuration; it is a pristine compiler comparison, not a claim that every library file was pristine.
The 2.4.1 guide comparison used its own untouched compiler, library and configuration.
No extra checkout was created.

The candidate was built from the canonical checkout with:

```sh
bin/nim c -d:release --mm:orc --skipUserCfg --skipParentCfg --noNimblePath \
  --parallelBuild:8 --lib:lib \
  --nimcache:pedro_notes/.build/iterator-capture/compiler-cache \
  --out:bin/nim-iterator-capture compiler/nim.nim
```

Before adding the second repair, the candidate was retained as `bin/nim-iterator-capture-first`.
Its regression passed all six Testament combinations: C/C++ × ORC/ARC/refc.
The test covers repeat traversal after the outer procedure returns, distinct factory instances, early loop exit, and mutation visible through a shared capture.
The original `/tmp/t2_case_9.nim` application reproducer also compiled and ran with the first-only candidate using `--path:/ext/bulk/compress/scratch`; application sources were not edited.

Focused invocation:

```sh
LD_LIBRARY_PATH=/nix/store/kysvfcf8d8v26rr32xfqji8ri2lczlqk-openssl-3.6.5/lib \
  pedro_notes/.build/upstream-refresh/testament/testament \
  --nim:/bprojs/nim_repo/bin/nim-iterator-capture-first \
  --colors:off --backendLogging:off --megatest:off \
  run tests/iter/tnestediteratorcapture.nim
```

With both final repairs, fresh complete category runs passed: `iter` had **90 passes, three declared skips, zero failures**, and `closure` had **35 passes, one declared skip, zero failures**.
Earlier category runs had respectively 11 and four environmental failures: the `node` mise shim rejected `--unhandled-rejections`, and one closure test could not load `libgc.so.1`.
All 14 affected JavaScript cases passed when retried with native Node on `PATH`; the Boehm test passed with its library directory on `LD_LIBRARY_PATH`.
See the companion note for the exact retry environment and commands.

## Limits

This is focused native regression and affected-category validation, not a full compiler bootstrap fixed-point, complete test suite, or cross-platform claim.
The inferred-factory destructor assertion is a separate defect; this repair alone intentionally leaves that regression failing.
Local build products and raw logs remain in ignored `pedro_notes/.build/iterator-capture/`.
