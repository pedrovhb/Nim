#!/usr/bin/env bash
# Run in a fresh Linux CI checkout. koch replaces bin/nim during bootstrap.
set -eo pipefail
source ci/funs.sh
nimBuildCsourcesIfNeeded
set -u

flags=(--skipUserCfg --skipParentCfg --hints:off)
bin/nim c --noNimblePath "${flags[@]}" koch
./koch installdeps libffi

# Use the same static archive in the compiler and in downstream VM hosts.
mkdir -p build
(
  cd build
  curl --fail --location --retry 3 -o libffi.tar.gz \
    https://github.com/libffi/libffi/releases/download/v3.4.8/libffi-3.4.8.tar.gz
  echo 'bc9842a18898bfacb0ed1252c4febcc7e78fa139fd27fdc7a3e30d9d9356119b  libffi.tar.gz' | sha256sum -c -
  tar -xzf libffi.tar.gz
  cd libffi-3.4.8
  ./configure --disable-shared --enable-static --disable-docs --with-pic
  make -j"$(nproc)"
)
./koch boot -d:release -d:nimUseLinenoise -d:nimHasLibFFI --path:./dist \
  --dynlibOverride:ffi --passL:build/libffi-3.4.8/.libs/libffi.a "${flags[@]}"
./koch tools "${flags[@]}"
