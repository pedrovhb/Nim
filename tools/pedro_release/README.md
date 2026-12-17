# Pedro's Nim toolchain for Linux

Download `nim-linux-x64.tar.xz` or `nim-linux-arm64.tar.xz` and `SHA256SUMS` from the same release.
The binaries target Linux with glibc 2.31 or newer on both architectures.
Run `getconf GNU_LIBC_VERSION` to check your system.
Compiling Nim programs requires a native C toolchain.
Atlas also uses the system OpenSSL libraries.

```sh
sha256sum --ignore-missing -c SHA256SUMS
tar -xJf nim-linux-x64.tar.xz
export PATH="$PWD/nim-linux-x64/bin:$PATH"
nim --version
```

Substitute `arm64` for `x64` on AArch64.
Keep the extracted directory together when moving it.
`REVISION` identifies the compiler commit and `DEPENDENCIES` lists the bundled VM dependencies.

## Run a trusted script in your application

Copy `host.nim` and `script.nim` from the distribution into a working directory.

```sh
nim c -d:release -d:nimcore -d:nimHasLibFFI host.nim
./host script.nim
```

The host reads the script at runtime, calls libc's `abs` through the VM and prints the current directory.
Change the script and rerun the executable without recompiling.
The example locates the standard library at its build-time path, so rebuild the host if you move the toolchain.

`-d:nimcore` adds the matching compiler sources to the import path.
`-d:nimHasLibFFI` selects the bundled bindings and links the native static library into the host.
For repeated interpreter lifetimes, also consider `--mm:orc -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments`.

The host enables `compiletimeFFI` and `vmopsDanger` before registering callbacks.
These allow native code execution and access to host operations including subprocesses.
Only load trusted code.
For ordinary compilation these features remain opt-in, for example `nim c --experimental:compiletimeFFI example.nim`.
