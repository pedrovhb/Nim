#!/usr/bin/env bash
set -euo pipefail

archive=$(realpath "$1")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
tar -xJf "$archive"
mv nim-linux-* "relocated Nim"
prefix="$PWD/relocated Nim"
export PATH="$prefix/bin:$PATH"
export HOME="$scratch/home"
export XDG_CACHE_HOME="$HOME/.cache"
mkdir "$HOME"
nim --version
nimble --version
nimsuggest --version
nimpretty --version

cat > check_ffi.nim <<'EOF'
proc cAbs(x: cint): cint {.importc: "abs", cdecl.}
static: doAssert cAbs(-42) == 42
EOF
nim c --hints:off --experimental:compiletimeFFI --noNimblePath check_ffi.nim
cp "$prefix/host.nim" .
nim c --hints:off -d:release -d:nimcore -d:nimHasLibFFI --noNimblePath host.nim
# A runner's installed libffi must not hide a missing static link.
for executable in "$prefix/bin/nim" host; do
  nm --defined-only "$executable" | grep -E ' [Tt] ffi_call$'
done
cp "$prefix/script.nim" .
./host script.nim > result
diff -u <(pwd) result
