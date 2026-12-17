# Closure iterators in the VM

## Symptom

The maintained Linux x86-64 release `4dde055b257c60727a8b8fe74436e118d230fc73` rejected even taking an iterator as a value.
The old [`tests/vm/tclosureiterator.nim`](../../tests/vm/tclosureiterator.nim) expected `Closure iterators are not supported by VM!`.
The bundled compiler and library reproduced that diagnostic.
This is a fork baseline, with no separate pristine-upstream run.

```nim
iterator iter(): int {.closure.} =
  yield 3

static:
  var x = iter
  doAssert x() == 3
  doAssert not finished(x)
  discard x()
  doAssert finished(x)
```

Each call should resume the same instance.
The call after the last yield should finish it, and `for` should skip that final call's return value.

## Cause and repair

`transf.transformBody` already runs lambda lifting and `transformClosureIterator`.
The resulting procedure stores its continuation and surviving locals in the closure environment.
The VM already passes this environment on indirect calls, but `vmgen` rejected the iterator symbol at two points.
Removing the checks alone still left `nkBreakState` without code generation and `finished` dependent on backend-specific emitted code.
Both now use `genFinished` to load the signed VM `int` immediately after the environment's `RootObj` header and test for a negative state.

Suspension in `try` exposed two further requirements of the same lowering.

* The exception and `finally` tables store `int16` labels.
  The generated indexing expressions claimed `int`, so the VM used an eight-byte load or store at a two-byte stride.
  This could skip handlers or loop indefinitely.
  Both expressions now take their type from the array element.
* Native exception helpers access the host runtime's `currException`.
  The VM instead keeps its visible exception in `currentExceptionA`.
  `opcRaise` replaces that value before the generated handler runs.
  The iterator switch callback also records the active handler in `currentExceptionB`, so the previous handler remains available when a nested exception arrives.
  The generated `:curExc` and `:externExc` values save and restore the iterator and caller contexts.
  The VM branches of the system helpers use normal Nim assignments to manage `Exception.up` and avoid a self-link when reraising the same object.
  NimScript provides the corresponding compiler procedures.
  Hosts that register the standard VM operations get these exception callbacks with or without `-d:nimcore`.

## Verification

On 17 December 2026 the source base was `c89bd93302e2f4015501972bc0c7802b509a0c9a`, differing from the release only in `AGENTS.md` and `readme.md`.
The release compiler at `/bprojs/nim_vm_lab/.build/dec17-release-check/nim-linux-x64/bin/nim` had SHA256 `bcb2b5c974dc709e17a3734fe676f853d703c5e856e5cea7e9951f456889075c`.
The local candidate had SHA256 `62928ac047cc6059cc93c7d8069d8ba50731189151c608c486bfd4fd277a7376`.

```sh
bootstrap=/bprojs/nim_vm_lab/.build/dec17-release-check/nim-linux-x64/bin/nim
"$bootstrap" c -d:release --mm:orc --skipUserCfg --skipParentCfg --noNimblePath \
  --parallelBuild:16 --lib:lib --nimcache:pedro_notes/.build/vm-iter/release-cache \
  --out:bin/nim-vm-iter-final compiler/nim.nim
bin/nim-vm-iter-final c -r tests/vm/tclosureiterator.nim
bin/nim-vm-iter-final e tests/vm/tclosureiterator.nim
```

The VM category passed all 152 cases in eight Testament batches, with native Node on `PATH`.
The regression runs at compile time and as a native program under ORC and refc.
It covers direct calls, captured locals, aliases, interleaving, empty traversal, early loop exit, explicit returns, nested handlers, caller exception identity and suspension inside `finally`.
It also passed `nim e`, `nim check` and JS compilation.
Additional Testament runs passed `tests/system/tcomparisons.nim` on C/C++/JS, `tests/iter/tyieldintry.nim` on C/C++ with both settings for strict definitions, and `tests/iter/tnestediteratorcapture.nim` on C/C++ with ORC/ARC/refc.

A native `nim_vm_lab/src/vm_lab.nim` host built with the candidate, local compiler sources and `-d:nimcore` used this checkout's library via `NIM_VM_STDLIB`.
In `run --plain`, appending `echo run()` to the lab probes produced `14` for `p10_closure_iterator` and `42` for `p22_async_procedure`.
In `session --plain`, a pending `await` resumed after a subsequent chunk completed the future and returned `42`.
A failed future handled in `except ValueError` returned `7`.
The regression passed in ordinary and NimScript modes both with this host and with a second host built without `-d:nimcore`.

## Limits

The shared lowering restores the caller's exception before evaluating a yield expression.
Consequently `yield getCurrentExceptionMsg()` inside an exception handler can read the caller's message on both native and VM paths.
Reading the exception into a local before yielding preserves the handler's value.
The change leaves that evaluation order and the VM's existing retention of raised exceptions unchanged.
NimScript exposes `getCurrentException`, but lacks the ordinary system module's `getCurrentExceptionMsg` declaration.
The async probes exercise future completion and failure without an operating-system event loop.
No full bootstrap, full compiler suite or cross-platform run was performed.
