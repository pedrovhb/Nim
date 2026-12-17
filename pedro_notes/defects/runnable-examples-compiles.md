# `nim doc` lowers unchecked examples during `compiles`

## Reproduction

Save this as `materialize.nim` and run `nim doc --index:only materialize.nim`.

```nim
import std/[lists, sequtils]

proc materialize*(items: SinglyLinkedList[string]): seq[string] =
  items.toSeq
```

The index should contain the exported procedure.
Instead, the Linux x86-64 release of this fork at `c7333fa34` reported `internal error: cannot inject destructors to node kind: nkFromStmt` at `lib/pure/collections/lists.nim:189`.
The same crash stopped the Linux and Windows documentation jobs at both `51aa15799` and `c7333fa34` while indexing `lib/packages/docutils/rst.nim`.

## Cause and repair

`nim doc` retains the unchecked body of `runnableExamples` on the declaration.
The documentation generator extracts the example and compiles it as a separate program.
Other compiler commands normally drop the example during semantic analysis.

`toSeq` uses `compiles` to select an implementation.
The fork's ownership checks lower a copy of the probe and can inline the linked-list `items` iterator, including its example.
`transformCall` preserved the entire example in this executable copy.
Destructor injection then tried to process the example's raw `from` statement.
In a reduced test, switching to a plain import moved the crash to the raw `for` loop.

`compiler/transf.nim` now emits an empty statement for the `mRunnableExamples` magic when lowering executable code.
The original declaration still supplies the example to `docgen`.
The change leaves ownership checks enabled for the rest of the probe and preserves diagnostics when an example itself is compiled.

## Verification and limits

```sh
mise run build tests/nimdoc/trunnableexamples_compiles.nim compiles
bin/nim-local doc --index:only --outdir:build/doc-check lib/packages/docutils/rst.nim
```

The [regression](../../tests/nimdoc/trunnableexamples_compiles.nim) failed with `nkFromStmt` on the unpatched release.
With the fix, the generic iterator's example was rendered and printed `EXAMPLE` exactly once.
The same test accepts one transfer of a move-only value and rejects a second use inside `compiles`.
In a separate negative control, an undeclared identifier in the example passed indexing and failed when `nim doc` compiled the generated example program.

The reduced linked-list example produced an index under ARC, ORC with cursor inference disabled, refc, and the C++ and JavaScript backends.
All four `tests/nimdoc` cases, seven `compiles` cases and four linear-ticket matrix entries passed.
The `nimdoc/tester.nim`, `booktester.nim` and `rsttester.nim` checks matched 40 reference files.
`./koch --nim:bin/nim-local doc --git.commit:devel` completed both the website and local documentation builds.
Each output contained the linked-list example and the index for `rst.nim`.
The example group for `lists.nim` ran successfully in each build.
These local results are from Linux x86-64.
