# WASI and WebAssembly Component Model Reactors

## When to Reach for This

Use this pattern when compiling Nim (`--os:wasi`) into reusable WebAssembly
Components (WASI Preview 2, `wasm32-wasip2`) that export WIT interfaces,
records, lists, `result<T, E>`, and linear `resource` handles via
`wit-bindgen c`, or when embedding Nim libraries (such as a VM/REPL engine)
inside a WASI host or composed component graph.

## The Naive Trap

Developers porting C or native Nim libraries to the WebAssembly Component Model
routinely hit four silent failure modes:

1. **Building a command module instead of a reactor.** Leaving `main()` enabled
   produces a WASI Command (`_start`), which tears down globals and cannot
   serve repeated host/component calls against persistent Nim ORC state.
2. **Forgetting reactor runtime initialization (or double-initializing).**
   Exported WIT functions run in a reactor without `main()`. If Nim globals and
   ORC roots are never initialized, allocations or global tables corrupt state;
   if `NimMain()` runs module teardown at exit, persistent globals are freed
   after the first call.
3. **Leaking or double-freeing across the Canonical ABI boundary.**
   `wit-bindgen c` transfers ownership of inbound strings/lists allocated via
   `cabi_realloc` to the exported callee (which must call `*_free`), while
   outbound strings/lists must be `malloc`-allocated (e.g. `*_string_dup_n`) so
   `wit-bindgen`'s `cabi_post_*` cleanup can free them. Passing a pointer to
   Nim-managed `string` or `seq` memory causes use-after-free or allocator
   mismatch crashes.
4. **Under-sizing the Wasm C shadow stack.** `wasi-sdk` defaults `wasm-ld` to a
   64 KiB shadow stack (`-z stack-size=65536`), which overflows silently into
   out-of-bounds traps on deeply recursive Nim workloads (such as AST/semantic
   passes in `compiler/nimrepl.nim`).

## The Pattern

Compile reactor components with `--os:wasi --noMain:on --mm:orc` (or
`-d:wasiReactor`), bind `wit-bindgen c` generated stubs via `{.compile.}` and
`{.passL.}`, pin Nim `ref object` resources with `GC_ref`/`GC_unref`, and copy
explicitly at the Canonical ABI boundary:

```nim
# service.nim (built with: nim c --os:wasi --noMain:on --mm:orc -d:release service.nim)
{.passC: "-Igen_service".}
{.compile: "gen_service/world.c".}
{.passL: "gen_service/world_component_type.o".}

const hdr = "gen_service/world.h"

type
  WitString {.importc: "world_string_t", header: hdr.} = object
    `ptr`: ptr uint8
    len: csize_t
  WitHandle {.importc: "exports_demo_own_box_t", header: hdr.} = object
    handle {.importc: "__handle".}: int32
  WitBoxRep {.importc: "exports_demo_box_t", header: hdr, incompleteStruct.} = object
  WitBorrowBox = ptr WitBoxRep

  NimBox = ref object
    items: seq[string]

proc witStringDupN(ret: ptr WitString, s: cstring, len: csize_t) {.
  importc: "world_string_dup_n", header: hdr.}
proc witStringFree(s: ptr WitString) {.
  importc: "world_string_free", header: hdr.}
proc witBoxNew(rep: ptr WitBoxRep): WitHandle {.
  importc: "exports_demo_box_new", header: hdr.}

proc toNimString(ws: WitString): string =
  if ws.len == 0 or ws.`ptr` == nil: return ""
  result = newString(int(ws.len))
  copyMem(addr result[0], ws.`ptr`, int(ws.len))

proc toWitString(s: string, dst: ptr WitString) =
  if s.len == 0:
    dst.`ptr` = nil
    dst.len = 0
  else:
    witStringDupN(dst, s.cstring, csize_t(s.len))

proc exports_demo_constructor_box(initial: ptr WitString): WitHandle {.exportc.} =
  let first = toNimString(initial[])
  witStringFree(initial)                  # callee owns inbound cabi_realloc memory
  var b = NimBox(items: @[first])
  GC_ref(b)                               # pin ORC ref for the linear handle lifetime
  result = witBoxNew(cast[ptr WitBoxRep](b))

proc exports_demo_box_destructor(rep: ptr WitBoxRep) {.exportc.} =
  if rep != nil:
    GC_unref(cast[NimBox](rep))           # deterministic release on handle drop

proc exports_demo_method_box_first(self: WitBorrowBox, ret: ptr WitString) {.exportc.} =
  let b = cast[NimBox](self)
  toWitString(b.items[0], ret)            # malloc-backed copy freed by cabi_post_*
```

Two build modes are supported out of the box when `WASI_SDK_PATH` is set (or
`wasi-sdk`'s `clang` is on `PATH`):

- **Direct Component emission (default `wasm32-wasip2`):**
  `nim c --os:wasi --noMain:on --mm:orc -d:release service.nim`
  invokes `wasi-sdk`'s `clang --target=wasm32-wasip2 -mexec-model=reactor` and
  `wasm-component-ld`, emitting a validated WebAssembly Component directly.
- **Explicit core-module + `wasm-tools component new` pipeline:**
  add `-d:wasiCoreModule` (passes `-Wl,--skip-wit-component`) to emit a core
  Wasm module carrying the embedded `component-type` section, then wrap it via
  `wasm-tools component new service_core.wasm -o service.wasm`.

## Why It Works & Key Invariants

- **Automatic, idempotent reactor initialization.** Under `--os:wasi` with
  `--noMain:on`, `--app:lib`, or `-d:wasiReactor`, Nim compiles with
  `-mexec-model=reactor`, guards `NimMain()` with `nimMainInitialized`, omits
  automatic global teardown at the end of `NimMainModule` (emitting
  `NimDestroyGlobals()` instead), and emits
  `__attribute__((constructor)) NimMainInit(void)` so `crt1-reactor.o`'s
  `_initialize` entry point initializes Nim before the first WIT call (opt out
  via `-d:nimWasiNoAutoInit`).
- **Clean export surface.** `lib/nimbase.h` marks `N_LIB_EXPORT` with
  `visibility("default"), used` (without forcing Wasm export names), so only
  `wit-bindgen`'s explicit `__attribute__((export_name("...")))` Canonical ABI
  entrypoints, `cabi_realloc`, `memory`, and `_initialize` appear as component
  exports.
- **Native ORC without `mmap`.** `lib/system/osalloc.nim` uses a `c_malloc`
  page-aligned allocator on WASI, so default `--mm:orc` and `--mm:arc` work
  without `-d:useMalloc` or emulated `<sys/mman.h>`.
- **Exact resource lifetime coupling.** Every `GC_ref(obj)` in a WIT
  `constructor` pairs 1-to-1 with `GC_unref(obj)` in the generated
  `*_destructor(rep)`, matching Component Model linear resource drops across
  isolated linear memories.

## Pitfalls & When Not to Use It

- **Always copy across the Canonical ABI boundary.** Never store a `WitString`
  pointer into a Nim `string` or return `addr s[0]` directly to `wit-bindgen`;
  `wit-bindgen` frees returned buffers with libc `free()`, whereas Nim's default
  ORC allocator uses page-aligned chunks (not raw `malloc` pointers).
- **Size the shadow stack for recursive code.** Pass
  `-d:wasiStackSize:4194304` (which emits `-Wl,-z,stack-size=4194304`) for
  parsers, evaluators, or compilers (including `compiler/nimrepl.nim`). When
  linking code that transitively imports POSIX `getpid` (such as compiler/VM
  embeddings pulling `dist/nimony/src/lib/vfs.nim`), pass
  `-d:wasiEmulatedGetpid` (which emits `-lwasi-emulated-getpid`; enabled
  automatically inside `compiler/nim.cfg`).
- **Component identifier naming.** Tools such as `wasm-tools compose` derive
  instance names from component filenames and require kebab-case stems (e.g.
  `my-service.wasm`, not `my_service.wasm`).
- **Single-threaded default and WASI preview flags.** `wasm32-wasip2` defaults
  to `threads:off`. Use `-d:wasiPreview1` for core Preview 1 modules,
  `-d:wasiPreview1 -d:wasiThreads` for `wasm32-wasip1-threads`,
  `-d:wasiPreview3` for experimental Preview 3, or `-d:wasiTarget:<triple>` for
  custom targets. Do not use `--os:wasi` for browser JS/DOM interop where
  Emscripten (`--os:emscripten`) or `nim js` is required.
