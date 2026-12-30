#!/usr/bin/env bash
set -euo pipefail

root=${1:-.}
revision=$(git rev-parse HEAD)
case $(uname -m) in
  x86_64) arch=x64 ;;
  aarch64) arch=arm64 ;;
  *) echo "Unsupported Linux architecture" >&2; exit 1 ;;
esac
name=nim-linux-$arch
mkdir -p build
stage=$(mktemp -d build/release.XXXXXXXX)
package=$stage/$name
mkdir -p "$package"/{bin,dist/libffi,dist/ftlc}
git archive "$revision" compiler lib config doc tools/dochack copying.txt nim.nimble |
  tar -xf - -C "$package"
echo "$revision" > "$package/REVISION"
for tool in nim nimble nimsuggest nimpretty nimgrep testament atlas nifler nifmake; do
  install -m755 "$root/bin/$tool" "$package/bin/"
done
"$package/bin/nim" --version | grep -Fx "git hash: $revision"

# The compiler imports these by relative path. Ship source, never Git metadata
# or the binding repository's prebuilt Windows DLLs.
for dep in checksums nimony libffi; do
  case $dep in
    checksums) files=(src LICENSE) ;;
    nimony) files=(src license.txt) ;;
    libffi) files=(libffi.nim LICENSE.txt) ;;
  esac
  git -C "$root/dist/$dep" archive --prefix="dist/$dep/" HEAD "${files[@]}" |
    tar -xf - -C "$package"
  echo "$dep $(git -C "$root/dist/$dep" rev-parse HEAD)" >> "$package/DEPENDENCIES"
done
native=$root/build/libffi
cp "$native/lib/libffi.a" "$package/dist/libffi/libnimvmffi.a"
cp "$native/LICENSE" "$package/dist/libffi/LICENSE.native"
echo "native libffi 3.4.8" >> "$package/DEPENDENCIES"

ftlc=$root/build/ftlc
install -m755 "$ftlc/ftlc" "$package/bin/ftlc"
cp "$ftlc/LICENSE" "$ftlc/apache-2.0.txt" "$package/dist/ftlc/"
cat "$ftlc/VERSION" >> "$package/DEPENDENCIES"

cat >> "$package/config/nim.cfg" <<'EOF'

@if nimcore:
  path="$nim"
@end
@if nimHasLibFFI:
  path="$nim/dist"
  dynlibOverride:ffi
  clibdir:"$nim/dist/libffi"
  clib:nimvmffi
@end
EOF
"$package/bin/nim" js -d:release --skipUserCfg --skipParentCfg --hints:off \
  "$package/tools/dochack/dochack.nim"
cp tools/pedro_release/{README.md,host.nim,script.nim} "$package/"
tar -C "$stage" -cJf "build/$name.tar.xz" "$name"
