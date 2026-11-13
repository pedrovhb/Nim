# NIM-VM-GLOBAL-001 — replacing a VM global loses its old owned storage

## Confirmed behavior

The unchanged [reproducer](repros/global_overwrite.nim) reproduces on both Nim `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` and `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. See the exact [baseline](results/baseline-global-overwrite.json) and [current](results/current-global-overwrite.json) commands and complete output.

It embeds the compiler VM, declares one exported string global and one ordinary setter procedure, then repeatedly replaces the global through each route. The measured quantity is the VM allocator's `bytesInUse`, relative to the initialized interpreter:

```text
direct write 1: 65536
direct write 2: 131072
direct write 3: 196608
script assignment 1: 196608
script assignment 2: 196608
script assignment 3: 196608
```

Each supplied string has 65,527 characters; together with the payload header and terminator this occupies exactly 65,536 bytes. That choice avoids allocator-size rounding confusing the observation. The test measures live VM allocations, not operating-system RSS or whether an allocator returns pages.

After the third direct write, only the third string is reachable through the global: two prior 64 KiB payloads have been orphaned. Ordinary script assignment then releases/replaces the currently reachable payload correctly and stops further growth; it cannot recover those first two lost allocations.

This is a mechanical ownership defect at the host-to-VM global-update boundary. It is separate from whole-interpreter disposal: the leak occurs during one interpreter's lifetime and the control uses that same interpreter.

## Causal source path

At the requested revision:

- `compiler/nimeval.nim::setGlobalValue` forwards directly to the VM implementation. Its documentation warns that the literal tree is not type checked.
- `compiler/vm.nim::setGlobalValue` resolves or allocates the global slot, computes its layout, executes `zeroMem` over that slot, then calls `storeValue(..., inConst = false)`.
- `compiler/vmvalue.nim::storeValue` requires a zeroed destination. Its string branch calls `storeString`.
- `compiler/vmmem.nim::storeString` allocates a fresh nonconstant payload through `newPayload` and stores its pointer. It is a constructor into fresh storage, not an assignment operation.
- The old pointer is erased before any release operation can see it.

Ordinary execution has a different path. `vm.nim::asgnValue`, `destroyValue`, the copy/sink/destroy opcodes, and generated ownership lowering release or transfer old payloads. The source-level setter in the test exercises that path.

The absence of a destroy before `zeroMem` is sufficient to explain the measured string leak. No speculative allocator or garbage-collector failure is needed.

## Why a one-line general fix deserves care

A replacement operation has to distinguish a fresh global from an initialized value. Adding a release for a fresh zero value is often harmless, but the API should make the initialization/assignment distinction explicit and preserve its invariants.

More significantly, `destroyValue` is explicitly documented as destruction **without hooks**. It handles strings, sequences and their nested payloads, arrays, tuples, objects, and NimNode handles. Its fallback does nothing for `tyRef`. Ordinary ref ownership and user hooks have other generated operations. Calling `destroyValue` before every overwrite would address the demonstrated plain-string case, but would not by itself establish a correct general assignment API.

Concrete review questions:

- Are ref globals and objects with user destructors supported by this untyped host API? `vmvalue.storeValue` can construct ref objects, so this is not merely an impossible input class.
- Should host replacement execute user-defined destruction/assignment hooks, or is the API intentionally a lower-level raw-value operation? If it is intentionally restricted, that restriction needs an explicit contract and an enforceable boundary.
- Strings/sequences nested in records, tuples, arrays and active variant branches need type-directed cleanup. Running destruction over inactive overlapping variant fields can double-free or interpret unrelated bits as pointers.
- NimNode handles have reference-count ownership independent of the raw payload allocator. Erasing them without decrementing leaks handles; decrementing shared/pinned nodes incorrectly can invalidate compiler ASTs.
- If conversion fails midway, destroying/zeroing the old global first can leave it unusable. Constructing into a temporary before replacement can preserve the old value, but cleanup of partially constructed temporaries still needs a defined failure path.
- Materialized source trees and destination storage can share compiler nodes even though the original string example copies text. Copy-before-destroy and reference retention must be checked at the actual ownership boundary; `asgnValue` already documents source/destination aliasing for memory values.
- Const payloads and immortal ref cells follow different release rules. Raw `dealloc` on a saved pointer is not a type-safe substitute.

These are considerations for implementation, not claims that this round separately reproduced every listed class. The executed leak/control pair is deliberately limited to ordinary strings.

## Suggested fix and PR boundary

Start with a VM global-replacement issue and one focused ownership PR, including a clearly stated supported-value contract. Keep whole-interpreter disposal, general `callRoutine` ownership, and unrelated VM allocator cleanup out of that PR.

A localized, type-aware replacement helper is preferable to changing `storeValue` to guess whether its destination is initialized: that helper is also used for constants, macro arguments, static parameters, newly allocated refs, and fresh call frames. Changing its construction contract would have a much broader blast radius.

For full language assignment semantics, investigate reusing generated assignment/destruction operations rather than assuming raw memory destruction is equivalent. If that requires substantial compiler-API design, separate it from a narrowly specified repair to already supported plain managed values; do not silently declare the full problem solved by the string regression.

## Regression design and current workaround

A future test should check bounded live memory during repeated replacement, then clear the reachable value and check return to the original live-allocation baseline. Cover empty/nonempty transitions and both initial creation and replacement. Add nested sequence/record payloads, active variant changes, ref values, NimNode handles, aliasing, and custom hooks according to the agreed support contract.

Prefer allocator counters or tracked destructor/handle counts over RSS. Choose sizes that avoid the current allocator's size-class accounting ambiguity. Exercise a conversion-error path if host error hooks permit recovery.

The verified present workaround is to export a concrete setter procedure in the interpreted code and invoke it through the VM's ordinary call path. This makes assignment pass through Nim's ownership lowering. It is not a proposed source patch and does not retroactively reclaim already orphaned storage.

