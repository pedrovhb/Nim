#!/usr/bin/env bash
set -euo pipefail

archive=$(realpath "$1")
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
tar -xJf "$archive"
mv nim-linux-* "relocated Nim"
prefix="$PWD/relocated Nim"
# Check every shipped tool, including the ones the smoke test doesn't run.
for tool in "$prefix"/bin/*; do
  required=$(readelf --version-info "$tool" | grep -oE 'GLIBC_[0-9.]+' | sort -V | tail -1 || true)
  if [[ -z $required ]]; then
    echo "${tool##*/} requires no GLIBC version (static)"
    continue
  fi
  echo "${tool##*/} requires $required"
  if ! printf '%s\n' "$required" GLIBC_2.31 | sort -VC; then
    echo "$tool exceeds the GLIBC_2.31 baseline" >&2
    exit 1
  fi
done
export PATH="$prefix/bin:$PATH"
export HOME="$scratch/home"
export XDG_CACHE_HOME="$HOME/.cache"
mkdir "$HOME"
nim --version
nimble --version
nimsuggest --version
nimpretty --version
ftlc --version

cat > check_ftlc.nim <<'EOF'
static: doAssert defined(ftlc)
echo "ftlc-ok:", 6 * 7
EOF
nim c --hints:off --skipUserCfg --skipParentCfg --cc:ftlc --noNimblePath check_ftlc.nim
./check_ftlc > ftlc_result
diff -u <(echo 'ftlc-ok:42') ftlc_result
nim c --hints:off --skipUserCfg --skipParentCfg --cc:ftlc -d:release --noNimblePath -o:check_ftlc_rel check_ftlc.nim
./check_ftlc_rel > ftlc_rel_result
diff -u <(echo 'ftlc-ok:42') ftlc_rel_result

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
