# IC reused native objects after a project header changed

## Symptom

At `c948a9c0e63c187420e06ab5d7c7502036ced909`, changing the function defined in a project header from returning 1 to returning 2 left the incremental program printing 1.
The same failure affected classic compilation with a warmed object cache.
The [regression](../../tests/compiler/ticlocalheader.nim) also adds a new header earlier in the include search order without touching any previously included file.

## Cause and change

The IC link rule observes emitted C, command flags and object metadata.
It cannot infer dependencies that the C preprocessor resolves later.
In particular, `extccomp` passes the project directory as an include path even for angle-bracket includes.

The existing source preflight now identifies project-local header pragmas and include search flags.
It uses a separate whole-program cache with forced C compilation for those builds.
It retains candidate names from ordinary angle-bracket includes in the configuration-specific eligibility record.
The driver checks the project directory for those names on every invocation, allowing a new project header to shadow a system header.
Late declarations that introduce an untracked local header or include search flag after scheduling are rejected with an `--ic:off` diagnostic.

## Validation and scope

The focused test covers same-timestamp header replacement, explicit include precedence, removal, implicit project lookup, a source `passC` include directory, newly shadowed system lookup and repeated rejection of a macro-generated header.
The source `passC` and `include_next` cases run under GCC or Clang on POSIX.
`mise run build` produced byte-identical release stages and passed the smoke test.
Testament passed all nine selected compiler IC cases, eight incremental regression cases and seven `trmacros` tests.

This is a conservative fast-path boundary for `header` pragmas.
It assumes a fixed standard library, system headers, compiler wrappers and ambient C toolchain settings.
It does not discover arbitrary `#include` directives embedded in foreign code, custom build steps or dependencies of externally supplied object files.
Use a clean cache when changing those inputs or overriding IC.
