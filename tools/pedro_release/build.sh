#!/usr/bin/env bash
# Run in a fresh Linux CI checkout. koch replaces bin/nim during bootstrap.
set -eo pipefail
source ci/funs.sh
nimBuildCsourcesIfNeeded
set -u

flags=(--skipUserCfg --skipParentCfg --hints:off)
bin/nim c --noNimblePath "${flags[@]}" koch
./koch installdeps libffi

# libffi may build in a target-specific subdirectory. Use its installed archive
# for both the compiler and downstream VM hosts.
mkdir -p build
prefix="$PWD/build/libffi"
(
  cd build
  curl --fail --location --retry 3 -o libffi.tar.gz \
    https://github.com/libffi/libffi/releases/download/v3.4.8/libffi-3.4.8.tar.gz
  echo 'bc9842a18898bfacb0ed1252c4febcc7e78fa139fd27fdc7a3e30d9d9356119b  libffi.tar.gz' | sha256sum -c -
  tar -xzf libffi.tar.gz
  cd libffi-3.4.8
  ./configure --prefix="$prefix" --disable-multi-os-directory \
    --disable-shared --enable-static --disable-docs --with-pic
  make -j"$(nproc)"
  make install
  install -m644 LICENSE "$prefix/LICENSE"
)
test -s "$prefix/lib/libffi.a"

# Bundle the static FTLC C/C++ compiler so --cc:ftlc works out of the box.
ftlc_version=0.5.6
case $(uname -m) in
  x86_64)
    ftlc_asset=ftlc-x64-linux
    ftlc_sha256=91c97fe194d2c23e0bd867b0983c1918a4f867c1cc067c904f2a988d5a6b2004
    ;;
  aarch64)
    ftlc_asset=ftlc-a64-linux
    ftlc_sha256=9345ec767622d87376f493a3b3bdda6f092770faba1b37741231d622479720ea
    ;;
  *)
    echo "Unsupported Linux architecture for FTLC" >&2
    exit 1
    ;;
esac
ftlc_dir="$PWD/build/ftlc"
mkdir -p "$ftlc_dir"
(
  cd "$ftlc_dir"
  base_url="https://github.com/rysana-os/ftlc/releases/download/${ftlc_version}"
  curl --fail --location --retry 3 -o "$ftlc_asset" "${base_url}/${ftlc_asset}"
  curl --fail --location --retry 3 -o LICENSE "${base_url}/LICENSE"
  curl --fail --location --retry 3 -o apache-2.0.txt "${base_url}/apache-2.0.txt"
  cat <<EOF | sha256sum -c -
${ftlc_sha256}  ${ftlc_asset}
c5bb7ace7bcf5b8c29c12907ddb747d1b1ca687f2c904df1a271a2310236ac9d  LICENSE
2397b88c94279a8b202a122e0f231bbdb8d82b520a70cdb06beabc6463e90211  apache-2.0.txt
EOF
  install -m755 "$ftlc_asset" ftlc
  printf 'ftlc %s %s\n' "$ftlc_version" "$ftlc_asset" > VERSION
)
test -x "$ftlc_dir/ftlc"

./koch boot -d:release -d:nimUseLinenoise -d:nimHasLibFFI --path:./dist \
  --dynlibOverride:ffi --passL:"$prefix/lib/libffi.a" "${flags[@]}"
./koch tools "${flags[@]}"
