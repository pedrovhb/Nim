# Object-constructor assignment loses staged fields when evaluation raises

## Symptom and independent reproduction

An assignment such as `value = Aggregate(first: makeItem(), text: fail(value))`
can lose the resource created for `first` when the later `text` expression
raises. The existing destination remains valid, but the newly staged field has
no owner that will release it during unwinding.

This reproduces with the pristine upstream Nim 2.4.2 compiler at
`b27dcb4f70883978e984e427cc24b64eeb7c875f`. In the minimal ordinary-assignment
probe, the old destination payload is destroyed once after its scope exits,
but the staged payload is never destroyed. The same probe fails with the
return-overwrite-only compiler. It does not require an explicit return,
interpreter creation, a cycle, or an ORC collector operation.

## Cause

`genSink` in `compiler/injectdestructors.nim` has an optimization for generated
object-constructor sinks: evaluate non-inert fields into separate temporaries,
destroy the old destination, then construct the new object in place. This avoids
placing a potentially enormous whole-object temporary on the stack.

The field temporaries were created with no initialization and were absent from
the containing scope's finalizer list. If a later field raised, earlier owned
field values remained in those unregistered temporaries. Cleanup of the original
destination does not release them because ownership has not yet been transferred.

Synthetic owner temporaries also need special treatment for `setjmp` exceptions.
They are introduced after the semantic pass that normally marks variables
volatile when writes must survive a longjmp. Merely adding finally cleanup
therefore passed `goto` but still failed optimized `setjmp` builds: the finally
block read non-volatile locals whose intervening writes were not preserved.

## Correction and ownership contract

For each staged field whose type has a destructor:

1. Default-initialize its temporary so cleanup is safe even if an earlier field
   raises before this field is evaluated.
2. Register its destructor in the existing scope-finally mechanism.
3. For `setjmp` exception handling, mark the synthetic temporary volatile so its
   owned value remains defined when finally cleanup runs after longjmp.
4. After successful in-place construction transfers ownership to the destination,
   mark the temporary moved so its registered cleanup cannot destroy that value
   a second time.

All field expressions still run before destruction of the previous destination.
An exception therefore leaves that destination available to the exception
handler. Non-owning field temporaries keep their existing treatment, and inert
fields such as `default(LargeArray)` continue to be constructed in place; the
whole-object stack optimization is preserved.

## Regression and results

`tests/arc/tconstructor_field_unwind.nim` declares all four ARC/ORC ×
goto/setjmp combinations in its Testament matrix. The regression verifies:

- A late field raises after two newly owned fields have been staged; both new
  payloads are released while the old destination stays valid.
- The first field raises; later fields remain unevaluated and cleanup of their
  initialized empty temporaries is safe.
- Successful replacement transfers ownership without duplicate destruction and
  may read the old destination on the RHS.
- A replacement can retain an aliased reference from the old object.
- Two caught failures followed by a successful retry in a loop release each
  staged payload exactly once, preserve the old value until success, and leave
  the successful replacement live until its normal scope exit.

All four combinations pass using the shared candidate compiler. The separate
return-overwrite regression also passes all four combinations against that same
binary. The compiler source tree is frozen across its recorded build, and the
output compiler SHA256 is
`e3e0f4739956f41c3b90061c8028d121995ce91b4df3ed58dadd50b01188a832`.

Run from the repository root after building the corrected compiler:

```sh
bin/nim c -r --mm:orc --exceptions:goto --skipUserCfg tests/arc/tconstructor_field_unwind.nim
bin/nim c -r --mm:orc --exceptions:setjmp --skipUserCfg tests/arc/tconstructor_field_unwind.nim
bin/nim c -r --mm:arc --exceptions:goto --skipUserCfg tests/arc/tconstructor_field_unwind.nim
bin/nim c -r --mm:arc --exceptions:setjmp --skipUserCfg tests/arc/tconstructor_field_unwind.nim
```

This correction concerns ownership in generated native code. It is independent
of the separately documented limits on destructor execution after VM defects.

## Evidence

- [Minimal ordinary-assignment probe](../validation/2026-11-14/metadata-roots/constructor_fields.nim)
- [Pristine and return-only baseline failures](../validation/2026-11-14/metadata-roots/constructor-fields-baseline.json)
- [Initial setjmp failure before volatile marking](../validation/2026-11-14/metadata-roots/shared-ownership-regressions-before-volatile.json)
- [Shared candidate build and source hashes](../validation/2026-11-14/metadata-roots/shared-compiler-build.json)
- [Passing constructor and return matrices](../validation/2026-11-14/metadata-roots/shared-ownership-regressions.json)
