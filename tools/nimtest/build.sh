#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
nim=$(realpath "$(command -v "${1:-nim}")")
base=${NIMTEST_SOURCE:-$(dirname "$(dirname "$nim")")}
dest=${2:-"${XDG_CACHE_HOME:-$HOME/.cache}/nimtest/worker"}
test -f "$base/compiler/nimrepl.nim" || {
  echo "Set NIMTEST_SOURCE to this fork's compiler source directory." >&2
  exit 2
}
mkdir -p "$(dirname "$dest")"
"$nim" c --skipUserCfg --skipParentCfg --noNimblePath --hints:off --warnings:off \
  --mm:orc --parallelBuild:4 -d:release -d:nimcore -d:nimCompilerCycleTracking \
  -d:nimCompilerOwnedComments --path:"$base" --nimcache:"$dest.cache" \
  --out:"$dest" "$here/worker.nim"
