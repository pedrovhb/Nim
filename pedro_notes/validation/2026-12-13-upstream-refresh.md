# Upstream refresh through e7bc11389

Local `devel` advanced from `afe528410` to `e7bc1138974d4455e2d3823138292ad0245a45f1`.
Merge `a0f4ffea7f11e70ef96cd45e47f8c0c739045167` integrates the [48 upstream commits](https://github.com/nim-lang/Nim/compare/afe528410...e7bc11389) into `pedro/devel` at `bdf3ff89e`.
Nim remains at 2.4.3.

## Compatibility and tooling

- JavaScript `json.parseJson` now raises `JsonParsingError` on malformed JSON.
  Code catching `JsSyntaxError` for this case should use the portable exception type.
- Upstream reverted the protection against observable partial writes in constructor assignments.
  The fork maintains a [separate correction](../defects/constructor-assignment.md).
- The VM avoids a second execution of `finally` on unhandled exceptions, and failed static evaluation inside `compiles` no longer crashes the compiler.
  The C++ backend resets a destroyed result on the exception path.
- Incremental builds support `koch boot --ic:on` and correct code generation for split exported globals and refc generic references.
  Nimsuggest avoids recompiling unchanged buffers.
- `strutils.rfind` clamps oversized end positions.
  POSIX temporary directories request mode `0700`, Android honors `TMPDIR`, and Windows `isRelativeTo` handles different drives and network shares.
  `asyncstreams` avoids a callback cycle, and `httpclient` releases its default SSL context at thread exit.
- The Nimble pin advances to 0.28.1 at `9d01187fd7f350e91e108b5e4ad9373dfe3c8f6e`.
  The Nix package uses the corresponding version and hash of the source including submodules.

## Integration baseline

The only merge conflict was in `compiler/injectdestructors.nim`.
The resolution preserved the fork's cleanup of owned fields while allowing upstream's deferred plain reads and constructor-specific move handling.
It kept the earlier definition of `isCapturedVar` used by the fork's diagnostics.

The local compiler from `7ace25d32` built the merged source in two release stages with ORC.
The second stage had SHA256 `cf2435954ac8526bc43c1be542be45a04ca69fc60da15207b924fe15b0396a23`.
Before the fork correction, 206 ARC, 127 destructor and 85 focused Testament cases passed.
Three incremental builds produced the expected output with the flags in their corresponding `_temp.nim.cfg` files.
The removed `t26712` regression failed separately.
The fork correction restores its checks and adds source-order, stack-allocation and unwind cases.

## Maintained compiler

Commit `4ecdf0c17` protects constructor assignments.
The [defect record](../defects/constructor-assignment.md) gives the baseline, the technical limits and the 691 passing Testament cases.
The final compiler also passed the incremental builds of `t26712` and `tconstructor_read_order`.

`nix build --no-link .#default .#nimble` passed on the corrected working tree, including the compiler install checks and Nimble's offline build with the packaged compiler.
The four changed compiler modules in the package matched the committed files byte for byte.
The packaged compiler ran `tconstructor_read_order` and `tconstructor_owner_unwind` in release mode with ORC, the latter with setjmp.
The full Testament suite and external VM lab were outside this run.
