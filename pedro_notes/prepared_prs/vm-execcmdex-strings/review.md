# Independent review: execCmdEx workingDir and input

**Result: no blockers found.** Reviewed by the callback-effects investigator on 10 November 2026. This was a read-only source/test/evidence review; no additional test run is claimed.

## Production change

The callback still reads the command from slot 0 and options from slot 1, calls the existing native `osproc.execCmdEx`, and converts the same result tuple. The public signature places `workingDir` and `input` in slots 3 and 4, matching the new accessors. Named arguments keep the environment slot at its existing native default. The callback remains under the existing `vmopsDanger` feature gate.

This is a coherent repair of two dropped string parameters. It does not implement the separate `StringTableRef` environment bridge, redesign process execution, mutate the parent working directory/environment, or change option/result handling. The proposed PR should continue to describe that explicit partial scope.

## Regression validity

The new test has three modes that independently expose stdin, working-directory, and combined behavior. The helper reads a relative marker file and all of stdin, making both arguments observable. Every mode also checks default and explicitly empty arguments. The combined case uses `options = {}` and returns exit code 7, checking that both the option path and nonzero child exit survive forwarding.

The same assertions execute in `static` and at runtime. The host helper is compiled from the test itself, avoiding a dependency on shell utilities. The helper and target-directory paths contain spaces and are quoted through the standard helpers. The native runner closes stdin; the driver's `finally` removes the temporary directory after the subprocess calls complete. The test has no external network dependency or persistent process.

The test's SHA-256 is `c478325f0782adacf510e8687be6a6798659762938ec3343decb7670753f49ec`, matching [regression.json](regression.json). The reviewed `compiler/vmops.nim` SHA-256 is `4b8726942e3da52298cdf378ec7e008dab5c0ac2377ede99d3b4f2153e02a939`.

## Recorded results checked

- All three direct modes fail on the baseline at their intended argument assertion and pass with the patched compiler.
- Testament reports all three baseline modes failing and all three patched modes passing.
- Existing `tests/vm/tvmopsDanger.nim` passes with the patched compiler.
- Without the feature flag, compile-time process execution remains rejected.
- The original compiler ignores a nonexistent working directory; the fixed compile-time callback produces `OSError`. The native control catches `OSError` and asserts it occurred. This establishes error propagation for the newly honored argument, not a claim about catching host callback exceptions inside interpreted code.

See [testament.json](testament.json) and [controls.json](controls.json) for the exact outputs. The evidence is focused Linux execution. The helper avoids platform-specific shell commands, but this review does not claim Windows/macOS or full-suite execution.
