#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
revision=$(git rev-parse HEAD)
name="nim-offline-${revision:0:8}"
scratch=$(mktemp -d "$PWD/.nim-offline.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

package="$scratch/$name"
mkdir "$package"
git archive "$revision" | tar -xf - -C "$package"

fetch_commit() {
  local url=$1 commit=$2 repo=$3
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || {
    printf 'Invalid source pin for %s: %s\n' "$url" "$commit" >&2
    return 1
  }
  git init -q --initial-branch=source "$repo"
  git -C "$repo" remote add origin "$url"
  git -C "$repo" fetch -q --depth=1 origin "$commit"
  git -C "$repo" update-ref HEAD "$commit"
}

koch_pin() {
  sed -nE "s/^ +$1 = \"([0-9a-f]{40})\".*/\1/p" "$package/koch.nim"
}

archive_repo() {
  local repo=$1 target=$2
  shift 2
  mkdir -p "$target"
  git -C "$repo" archive HEAD "$@" | tar -xf - -C "$target"
}

vendor() {
  local project=$1 pin=$2 target=$3
  fetch_commit "https://github.com/nim-lang/$project.git" "$pin" "$scratch/$project"
  archive_repo "$scratch/$project" "$package/$target"
  printf '| `%s` | `%s` |\n' "$target" "$pin" >> "$revisions"
}

bootstrap_url=$(sed -n 's/^nim_csourcesUrl=\(.*\)$/\1/p' "$package/config/build_config.txt")
bootstrap_pin=$(sed -n 's/^nim_csourcesHash=\(.*\)$/\1/p' "$package/config/build_config.txt")
fetch_commit "$bootstrap_url" "$bootstrap_pin" "$scratch/bootstrap"
git -C "$scratch/bootstrap" bundle create "$package/csources_v4.bundle" HEAD

revisions="$scratch/revisions"
printf '| Nim fork | `%s` |\n| C bootstrap | `%s` |\n' "$revision" "$bootstrap_pin" > "$revisions"
vendor checksums "$(koch_pin ChecksumsStableCommit)" dist/checksums
vendor nimony "$(koch_pin NimonyStableCommit)" dist/nimony
vendor atlas "$(koch_pin AtlasStableCommit)" dist/atlas
vendor sat "$(koch_pin SatStableCommit)" dist/atlas/dist/sat
vendor nimble "$(koch_pin NimbleStableCommit)" dist/nimble

# Use Nimble's gitlinks, including nested ones, as the source of dependency pins.
git -C "$scratch/nimble" checkout -q HEAD
git -C "$scratch/nimble" submodule update --quiet --init --recursive --depth=1
export package revisions
git -C "$scratch/nimble" submodule foreach --quiet --recursive '
  set -eu
  target="dist/nimble/$displaypath"
  case "$displaypath" in
    vendor/zippy) set -- . ":(exclude)tests" ;;
    vendor/bearssl/bearssl/csources) set -- . ":(exclude)T0Comp.exe" ;;
    *) set -- ;;
  esac
  mkdir -p "$package/$target"
  git archive "$sha1" "$@" > "$revisions.tar"
  tar -xf "$revisions.tar" -C "$package/$target"
  printf "| \`%s\` | \`%s\` |\n" "$target" "$sha1" >> "$revisions"
'

cat > "$package/OFFLINE-BUILD.md" <<'EOF'
# Build Nim offline

Extract the archive and open a shell in its top-level directory.
Have Git and a supported C toolchain installed on the destination machine.
On Linux and macOS, install make. On Windows, use a Command Prompt with Git and MinGW GCC on PATH.
Allow roughly 3 GB for the checked-out bootstrap C sources and additional space for compilation.

## Linux and macOS

```sh
git clone csources_v4.bundle csources_v4
sh build_all.sh
bin/nim --version
```

Set `NIMCORES` before running the script to limit bootstrap build parallelism.

## Windows

```bat
git clone csources_v4.bundle csources_v4
build_all.bat
bin\nim.exe --version
```

Git clones the C bootstrap from the local bundle.
The standard build compiles Nim, Nimble, Atlas, and the other bundled tools.
Atlas needs the system OpenSSL runtime libraries available to the dynamic loader.

## Source revisions

| Component | Commit |
| --- | --- |
EOF
cat "$revisions" >> "$package/OFFLINE-BUILD.md"

tar -czf "$scratch/$name.tar.gz" -C "$scratch" "$name"
mv -f -- "$scratch/$name.tar.gz" "$name.tar.gz"
printf '%s\n' "$name.tar.gz"
