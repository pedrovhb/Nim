# RFC W-3: `=preDestroy` Type-Bound Hook (Pre-Field Custom Teardown)

## Motivation

In FFI-heavy Nim codebases (such as `nimjax`'s WebGPU/XLA/CUDA backends), wrapper objects routinely combine raw C handles with managed Nim containers (`Table`, `seq`, `string`, `ref`, nested objects):

```nim
type WgpuBackend = object
  deviceHandle: pointer
  pipelines: Table[string, WgpuPipeline]
  buffers: seq[WgpuBuffer]
```

Previously, defining `proc `=destroy`(b: var WgpuBackend)` **completely suppressed** compiler-generated field destruction. Authors had to manually invoke `=destroy` on every managed field—often resorting to fragile hacks such as `cast[ptr Table[...](unsafeAddr b.pipelines)[]` or `=destroy(b.pipelines)`—and any newly added managed field silently leaked unless the destructor was kept in lockstep.

## Design Decision: `=preDestroy` Hook vs. `{.autoDestroyFields.}` Pragma

We chose a dedicated `=preDestroy` type-bound hook (`attachedPreDestroy` in `TTypeAttachedOp`) rather than an `{.autoDestroyFields.}` pragma on `=destroy`:

1. **Idiomatic hook family:** Matches Nim's existing `=destroy`, `=copy`, `=sink`, `=dup`, `=wasMoved`, and `=trace` hook grammar with zero new pragmas or parser changes.
2. **Unambiguous semantics & mutual exclusion:** Defining both `=destroy` and `=preDestroy` on the same type is a compile-time error (`semstmts.nim`), preventing accidental mixing of manual-field and auto-field teardown.
3. **Clean interaction with `=sink` & `=wasMoved`:** Because `destructorOverridden(g, t)` returns `true` whenever `hasPreDestroy(g, t)` holds, the compiler-generated `=sink` automatically invokes `=destroy(dest)` before overwriting `dest`, releasing old FFI handles and managed fields with zero leaks. `wasMoved` zero-initializes the object, so standard handle guards (`if b.deviceHandle != nil:`) prevent double-free without suppressing field cleanup.
4. **Non-var destructor compatibility (`-d:nimPreviewNonVarDestructor`):** `symPrototype` preserves `dest.typ = var T` on the synthesized `=destroy` when `=preDestroy` takes `var T`, while also supporting non-var `proc `=preDestroy`(x: T)`.
5. **Inheritance, generics, `ref object`, and `distinct`:**
   - **Order of execution:** `T.=preDestroy(x)` runs **before** any managed field of `T` is destroyed, so `=preDestroy` can still read `x.pipelines`, `x.label`, etc.
   - **Inheritance:** `Derived.=preDestroy` -> `Derived` fields -> `Base.=preDestroy` -> `Base` fields (handled in `fillBodyObjT` when walking parent object types).
   - **Generics:** Generic `proc `=preDestroy`[K, V](x: var GpuCache[K, V])` is instantiated lazily via `instantiateGeneric` + `patchBody` in `produceSym` and `fillBodyObjT`, and propagated through `createTypeBoundOps`.
   - **Effects:** Automatically annotated `{.raises: [].}` identically to `=destroy` (`semstmts.nim` + `sempass2.nim`).
   - **IC / NIF support:** `attachedPreDestroy` is serialized/deserialized in `compiler/ast2nif.nim` (`PreDestroyU`).

## Syntax

```nim
proc `=preDestroy`(b: var WgpuBackend) =
  if b.deviceHandle != nil:
    for _, p in b.pipelines:
      wgpuPipelineRelease(p)
    wgpuDeviceRelease(b.deviceHandle)
    b.deviceHandle = nil
# Compiler synthesizes `=destroy(b)` that calls `=preDestroy(b)` and then
# emits standard compiler-generated teardown for `pipelines`, `buffers`, etc.
```

## Implementation Summary

- `compiler/astdef.nim`, `compiler/ast.nim`: Added `attachedPreDestroy` to `TTypeAttachedOp` and `preDestroy` accessor.
- `compiler/ast2nif.nim`: Added NIF hook tag `PreDestroyU` for incremental compilation round-tripping.
- `compiler/semdata.nim`, `compiler/sempass2.nim`: Registered `=predestroy` in `AttachedOpToStr` and effect checking.
- `compiler/semstmts.nim`: Bound `=preDestroy` in `semOverride` / `bindTypeHook` / `bindHookToType` with signature validation, `{.raises: [].}` enforcement, and mutual-exclusion check against `=destroy`.
- `compiler/injectdestructors.nim`: Treated `=preDestroy` alongside `=destroy` during destructor injection checks.
- `compiler/liftdestructors.nim`: Synthesized `=destroy` calls to `=preDestroy` before field destruction (`produceSym`, `fillBodyObjT`), marked `destructorOverridden` true for `=sink` generation, handled generic instantiation, `ref object`, `distinct`, and `nimPreviewNonVarDestructor`.
- `tests/arc/tpredestroy_fields.nim`: End-to-end test suite across `--mm:orc`, `--mm:arc`, and `--mm:orc -d:nimPreviewNonVarDestructor` covering FFI+Table/seq/string/ref ordering, `move`/`sink`/`wasMoved`, generics, inheritance, nested objects, `ref object`, value-param `=preDestroy`, leak stress loop, and negative compile-time checks.
