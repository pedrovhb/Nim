# Infer indirect closure dependencies before copying routine types

## Symptom and expected behavior

A nested routine can need an enclosing environment solely because it calls or returns a sibling closure.
If its inferred type is copied before lambda lifting discovers this dependency, the resulting procedure type can retain the `nimcall` representation while the routine itself is changed to `closure`.
Returning such a value or placing it in a generic container can generate invalid C or crash destructor injection.

The ordinary-procedure reduction is:

```nim
type Holder[F] = object
  callback: F

proc makeHolder(value: int): auto =
  proc read(): int = value
  proc indirect(): int = read()
  Holder[typeof(indirect)](callback: indirect)

doAssert makeHolder(42).callback() == 42
```

The callback must retain the environment needed by `read` after `makeHolder` returns.
The iterator variant adds a factory containing a closure iterator that calls a sibling capturing iterator.
Wrapping its source in a generic view and consuming it through inline `items` produces the original `injectdestructors` assertion.
Both variants, and a sibling closure returned as a value, are retained in [`tests/closure/tindirectcaptureinference.nim`](../../tests/closure/tindirectcaptureinference.nim).

## Cause and change

`semCaptureSym` inferred closure calling conventions only from captured variables.
Resolved routine calls did not invoke it for the selected callee.
Consequently, an indirect dependency could remain invisible until `detectCapturedVars` changed the caller's convention during backend lowering.
By then `typeof`, inferred results and generic instantiations had already copied a procedure type with the old convention.
Destruction operations could likewise have been selected for the old non-owning representation.
The assertion is downstream evidence of this inconsistency, not a missing special case in destructor injection.

`semCaptureSym` now records known enclosing-environment dependencies on routine symbols and recognizes references to nested routines with that dependency.
The routine-only `sfCapturesEnv` alias uses an existing symbol-flag bit whose other meanings apply to parameters and fields; no new serialized flag ordinal is introduced.
`semCaptureSym` writes it on the directly capturing routine and on intermediate routines in `propagateClosure`; its indirect-dependency predicate is the only new reader.
Existing `sfTemplateParam` readers in `semexprs`, `semtempl` and `evaltempl` require parameter symbols, while `sfCapturedLocal` readers in `astalgo`, `ccgtypes` and `jsgen` operate on fields.
The existing `compiler/ic/enum2nif.nim` mapping writes this bit as `t0` and reads it back as `sfTemplateParam`, preserving the alias without a new format tag.
`semResolvedCall` applies that analysis to the selected, instantiated callee.
The existing lexical-owner walk propagates the dependency through intermediate routines before their types escape semantic analysis.
Direct references to closure values use the existing `semCaptureSym` call in `semExpr`.
The existing generic-routine and explicit-calling-convention checks remain in place.
Closure calling convention alone is insufficient evidence: a stateless closure iterator has iteration state but no enclosing environment.
The regression preserves a `nimcall` reader of such an iterator, and separately verifies an explicitly annotated iterator that really captures an outer value.

## Independent baseline and validation

Validation used the source base, build command and executable hashes recorded in [nested iterator capture](nested-iterator-capture.md).
The first repair only changes `liftForLoop`; this second repair changes `semCaptureSym` in the same file, adds the flag alias in `compiler/astdef.nim`, and updates `semResolvedCall` in `compiler/semcall.nim`.
They are separate hunks and separate defects.
The iterator portion of this second regression needs both repairs; the ordinary-procedure cases do not rely on iterator lowering.

Final modified compiler-source SHA256 values, relative to the recorded clean base:

| File | SHA256 |
| --- | --- |
| `compiler/astdef.nim` | `588e2180cc8cb2881f076f5528223fd1753ebf641ed462ed2799591c83970845` |
| `compiler/lambdalifting.nim` | `33d7c6975420179a5fe3c33bcd0b52cd5f49f3c2ffa598c6893484a3bcdcacc9` |
| `compiler/semcall.nim` | `7a6d2f7f2de3eab14a3b885c670ea9788611e8e97c20a326d13a7bc1f1a90cf8` |

The complete regression fails on pristine upstream compiler executable `bin/nim-upstream` (2.4.2, `b27dcb4f...`) with:

```text
injectdestructors.nim(552, 13) `not containsManagedMemory(nTyp)`
```

It still fails on `bin/nim-iterator-capture-first`, after the iterator lowering repair:

```text
injectdestructors.nim(569, 13) `not containsManagedMemory(nTyp)`
```

The untouched guide compiler/library at `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` reproduces the same assertion at line 543 on the isolated iterator reduction.
Its compiler SHA256 is `536d018b5fe65974fd595774e5c0dc1f3484e37828c6c606f6429b217cd39aea`.
The simpler ordinary-procedure reduction instead generates invalid closure-member accesses in C on the 2.4.2 upstream compiler.

Baseline invocation for the durable regression:

```sh
bin/nim-upstream c --skipUserCfg --skipParentCfg --noNimblePath \
  --nimcache:pedro_notes/.build/iterator-capture/inference-up-cache \
  --out:pedro_notes/.build/iterator-capture/inference-up \
  tests/closure/tindirectcaptureinference.nim
```

The final regression passed **all six C/C++ × ORC/ARC/refc combinations** with `bin/nim-iterator-capture` in the final complete `closure` category run.
The equivalent focused invocation is:

```sh
LD_LIBRARY_PATH=/nix/store/kysvfcf8d8v26rr32xfqji8ri2lczlqk-openssl-3.6.5/lib \
  pedro_notes/.build/upstream-refresh/testament/testament \
  --nim:/bprojs/nim_repo/bin/nim-iterator-capture \
  --colors:off --backendLogging:off --megatest:off \
  run tests/closure/tindirectcaptureinference.nim
```

A generated, self-contained copy of the original application scenario, with the explicit factory closure annotation removed, also compiled and ran successfully.
The user application files were read only.

Affected-category commands used the same runner/options with `cat iter` and `cat closure`.
Initial totals on the earlier candidate (`a265bcfdc19b30147cf3f6712f6fcb50fa232c9ca2f05e5dd8277ee412047ee3`) were `iter`: 79 passed, three skipped, 11 environmental failures; `closure`: 31 passed, one skipped, four environmental failures.
There were no remaining category failures after the following retries:

```sh
export PATH=/nix/store/3kfmdqn711fqcc2y1qnjssancqf7b36l-nodejs-24.22.2/bin:$PATH
export LD_LIBRARY_PATH=/nix/store/kysvfcf8d8v26rr32xfqji8ri2lczlqk-openssl-3.6.5/lib:/nix/store/4ii65l0xc14p3amwjx28bg7f38g8mmkh-boehm-gc-8.2.12/lib
for test_file in tests/closure/t26353.nim tests/closure/t8550.nim tests/closure/tnested.nim \
  tests/iter/t1550.nim tests/iter/t16076.nim tests/iter/t21306.nim tests/iter/t26324.nim \
  tests/iter/t2771.nim tests/iter/t6269.nim tests/iter/tanoniter1.nim \
  tests/iter/tclosureiters.nim tests/iter/titer11.nim tests/iter/titer12.nim tests/iter/titer_issues.nim
do
  pedro_notes/.build/upstream-refresh/testament/testament \
    --nim:/bprojs/nim_repo/bin/nim-iterator-capture --targets:js \
    --colors:off --backendLogging:off --megatest:off run "$test_file"
done
pedro_notes/.build/upstream-refresh/testament/testament \
  --nim:/bprojs/nim_repo/bin/nim-iterator-capture \
  --colors:off --backendLogging:off --megatest:off run tests/closure/tboehmdeepcopy.nim
```

After refining inference to preserve stateless iterator callers, both complete categories were rerun on the final candidate with the corrected environment above.
Final outcomes are **90 iterator passes / three declared skips / zero failures** and **35 closure passes / one declared skip / zero failures**.
These final runs include all six combinations of both final regressions, including the destructor-assertion scenario and the stateless calling-convention control.

## Limits

The change addresses lexical indirect captures whose callee convention is known during semantic analysis.
It does not redesign forward declaration or recursive-group inference, remove existing generic-capture restrictions, or change the language's explicit calling-convention rules.
Validation covers affected categories and native memory-manager/backend combinations, not every compiler category, a fixed-point bootstrap, or every platform.
Incremental compilation and old serialized caches were not separately tested.
No assertion was suppressed and no application workaround was added.
