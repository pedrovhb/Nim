# Cross-Target Verification (C / VM / JS & Negative Tests)

## When to Reach for This

Reach for this pattern whenever you build a library or core module intended to
work across native C (`--mm:arc`, `--mm:orc`, debug and `-d:release`),
compile-time Nim VM (`const`/`static`), and JavaScript (`nim js`), or whenever
correctness depends on **compile-time rejections** (linear types, concept
contracts, visibility boundaries).

## The Naive Trap

Two verification habits leave silent bugs in multi-target Nim code:

1. **Testing only `nim c -r` in debug mode.** A C debug run misses:
   - `nim js` codegen and runtime divergences (`sfAddrTaken` sink boxing, 32-bit
     `int` vs. 64-bit C/VM `int`, `float` formatting/precision edge cases, and
     UTF-16 `cstring` interop vs. UTF-8 `string`).
   - `--mm:arc` vs. `--mm:orc` leaks in manual `wasMoved` sinks.
   - `-d:release` check elision (`objChecks`, bounds checks) or optimizer
     differences.
   - Compile-time Nim VM evaluation bugs.
2. **Checking only `exitCode != 0` in negative compile-time tests.**
   If a negative test script asserts `execCmd(...) != 0` without checking the
   compiler diagnostic, a broken import, renamed symbol, or syntax typo keeps
   the test "green" even after the linear check or concept rule silently stops
   firing.

## The Pattern

Combine two lightweight techniques that require zero external test frameworks:

### 1. Zero-Infrastructure 3-Engine Differential Oracle

Structure each pure test suite as a deterministic function returning a canonical
digest/transcript, evaluate it at compile time via `const`, and assert equality
against the runtime execution on every backend. For manual `wasMoved` / linear
code, pair that with a runtime ARC/ORC bounded-memory assertion outside `const`
(note: inside a shared proc that also runs at compile time, `nimvm` cannot be
negated—use `when not defined(js): when nimvm: discard else: ...`):

```nim
# t_oracle.nim
import std/[algorithm, strutils]

proc renderPairs(pairs: openArray[(string, int)]): string =
  var sorted = @pairs
  sorted.sort(proc (a, b: (string, int)): int = cmp(a[0], b[0]))
  var parts: seq[string]
  for (k, v) in sorted:
    parts.add(k & "=" & $v)
  parts.join(";")

proc runSuite(): string =
  let a = renderPairs([("b", 2), ("a", 1), ("c", 3)])
  let b = renderPairs([("z", 0), ("m", -4)])
  a & "|" & b

# 1. Nim VM evaluates runSuite() at compile time.
const vmDigest = runSuite()
# 2. Target backend (C ARC, C ORC, C -d:release, or JS) evaluates it at runtime.
let rtDigest = runSuite()
doAssert rtDigest == vmDigest, "VM/runtime drift:\n  vm=" & vmDigest & "\n  rt=" & rtDigest

# 3. Runtime ARC/ORC memory-stability check (warm up, then bound heap growth).
when not defined(js):
  for _ in 0 ..< 100:
    discard runSuite()
  when defined(gcOrc):
    GC_fullCollect()
  let beforeMem = getOccupiedMem()
  for _ in 0 ..< 5000:
    discard runSuite()
  when defined(gcOrc):
    GC_fullCollect()
  let afterMem = getOccupiedMem()
  doAssert afterMem <= beforeMem + 4096,
    "Unexpected heap growth: " & $beforeMem & " -> " & $afterMem
```

Run the same file across the backend matrix with warning gates enabled:

```sh
nim c  -r --mm:arc --warningAsError:UnusedImport --warningAsError:UnreachableCode t_oracle.nim
nim c  -r --mm:orc --warningAsError:UnusedImport --warningAsError:UnreachableCode t_oracle.nim
nim c  -r --mm:arc -d:release t_oracle.nim
nim js -r t_oracle.nim
```

### 2. Diagnostic-Pinned Negative Compile-Time Tests

Pin every negative compile-time test to an **exact expected diagnostic
substring** across `--mm:arc`, `--mm:orc`, and `nim js`. On this fork,
`nim check` runs destructor injection for fast semantic feedback, while full
`nim c` / `nim js` compilation is still required to catch backend codegen bugs
(such as `sfAddrTaken` JS boxing) and `when defined(js):` branches:

```nim
# neg_runner.nim (native host test runner; uses std/osproc)
import std/[os, osproc, strutils]

proc assertCompileFails*(nimBin, targetArgs, filePath, expectedDiag: string) =
  let cmd = quoteShell(nimBin) & " " & targetArgs & " --hints:off " & quoteShell(filePath)
  let (output, exitCode) = execCmdEx(cmd)
  doAssert exitCode != 0,
    "Expected failure but compiled cleanly: " & cmd
  doAssert expectedDiag in output,
    "Failed for the WRONG reason on " & cmd &
    "\nExpected substring: " & expectedDiag &
    "\nActual output:\n" & output
```

Inside this repository's Testament suite, express the same contract declaratively
with `targets`, `matrix`, and `errormsg` (see [`../testament.md`](../testament.md)):

```nim
discard """
  cmd: "nim $target $options $file"
  targets: "c js"
  matrix: "--mm:arc; --mm:orc"
  action: "reject"
  errormsg: "Lease must be explicitly committed or rejected"
"""
```

## Why It Works & Key Invariants

- **Three independent engines from one test file.** The Nim VM interprets AST /
  bytecode during compilation, `nim c` emits C with ARC/ORC destructor lowering,
  and `nim js` lowers to JavaScript. Comparing `const vmDigest == runSuite()`
  turns the VM into an automatic differential oracle against both C and JS with
  zero fixture files to maintain.
- **Actual leak detection, not a no-op loop.** Warming up the allocator and
  comparing `getOccupiedMem()` before and after a multi-thousand-iteration loop
  (with `GC_fullCollect()` under ORC) catches omitted `move`/`reset` drains
  immediately on both `--mm:arc` and `--mm:orc`.
- **No false-green negative tests.** Checking `expectedDiag in output` ensures
  the negative fixture still imports valid modules, resolves every symbol, and
  fails *specifically* at the intended linear, concept, or visibility check—and
  running the check across ARC, ORC, and JS guarantees no backend silently skips
  the diagnostic.

## Pitfalls & When Not to Use It

- **Canonicalize non-deterministic ordering before digesting.** `Table` and
  `HashSet` iteration order is not a cross-target contract; sort keys or records
  before building `vmDigest`.
- **Mind target-dependent numeric widths and JS interop strings.** On Nim 2.x
  JS, plain `int` is 32-bit (`sizeof(int) == 4`, `high(int) == 2147483647`)
  rather than 64-bit as on 64-bit C/VM, `float` edge formatting/precision can
  diverge across runtimes, and JS `cstring` boundaries use UTF-16 code units
  while Nim `string` is UTF-8 bytes. Keep shared digests within 32-bit `int`
  (or explicit `int64`) and explicit fixed-precision formatters.
- **Keep `const vmDigest` lightweight.** Heavy stress loops and
  `getOccupiedMem()` checks belong at runtime outside `const` (guarded by
  `when not defined(js):` at module level, or `when not defined(js): when nimvm:
  discard else: ...` inside a shared proc) so compile times stay fast and VM
  instruction limits are never hit.
- **When not to use it:** Code whose core purpose is host OS I/O, FFI, raw
  pointer manipulation, or platform-specific threading cannot run in `const` or
  `nim js`; keep the pure state-machine/formatter core separated so this pattern
  can still verify the pure core while thin integration tests cover the I/O edge.
