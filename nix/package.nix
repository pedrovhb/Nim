{ lib, stdenv, fetchurl, fetchFromGitHub, makeWrapper, sourceRevision ? "" }:

let
  bootstrap = stdenv.mkDerivation {
    pname = "nim-bootstrap";
    version = "2.4.2";
    src = fetchurl {
      url = "https://nim-lang.org/download/nim-2.4.2.tar.xz";
      hash = "sha256-sov02h/ORtup0WaFyYGz1emN6NsbYNZvJ5sL0q8tghE=";
    };
    enableParallelBuilding = true;
    installPhase = "install -Dt $out/bin bin/nim";
  };

  # Use the same dependency revisions as koch boot.
  dependency = repo: pin: hash: fetchFromGitHub {
    owner = "nim-lang";
    inherit repo hash;
    rev = lib.head (builtins.match ".*[[:space:]]${pin} = \"([0-9a-f]+)\".*" (builtins.readFile ../koch.nim));
  };
  checksums = dependency "checksums" "ChecksumsStableCommit" "sha256-EwGpWSzWeEt8KLracRUle8KFb/2c6Ndz1Sqm3FhBvRY=";
  nimony = dependency "nimony" "NimonyStableCommit" "sha256-pyleQneQ0JiwUbaem1SBwMpAZYParppKI3Uwit6kR7s=";
in
stdenv.mkDerivation {
  pname = "nim-pedro";
  version = "2.4.5";
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.intersection (lib.fileset.gitTracked ../.) (lib.fileset.unions [
      ../compiler ../config ../copying.txt ../doc ../lib ../nim.nimble ../tools/dochack
    ]);
  };
  nativeBuildInputs = [ makeWrapper ];
  strictDeps = true;
  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    export XDG_CACHE_HOME="$TMPDIR/cache"
    mkdir -p bin dist
    ln -s ${checksums} dist/checksums
    ln -s ${nimony} dist/nimony
    cp ${bootstrap}/bin/nim bin/nim-bootstrap
    flags=(-d:release --mm:orc --noNimblePath --skipUserCfg --skipParentCfg
           --parallelBuild:"$NIX_BUILD_CORES" --lib:lib)
    bin/nim-bootstrap c "''${flags[@]}" --out:bin/nim-stage1 compiler/nim.nim
    bin/nim-stage1 c "''${flags[@]}" -d:gitHash=${lib.escapeShellArg sourceRevision} --out:bin/nim compiler/nim.nim
    for helper in nifler nifmake; do
      bin/nim c "''${flags[@]}" --out:"$PWD/bin/$helper" "dist/nimony/src/$helper/$helper.nim"
    done
    bin/nim js -d:release tools/dochack/dochack.nim
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    prefix=$out/libexec/nim
    mkdir -p "$prefix/bin" "$out/bin"
    cp -r compiler config copying.txt dist doc lib nim.nimble tools "$prefix/"
    install -t "$prefix/bin" bin/{nim,nifler,nifmake}
    makeWrapper "$prefix/bin/nim" "$out/bin/nim" --suffix PATH : ${lib.makeBinPath [ stdenv.cc ]}
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    cd "$TMPDIR"
    cat > smoke.nim <<'EOF'
    import std/[compilesettings, strutils]
    echo querySetting(SingleValueSetting.libPath)
    doAssert "nim".toUpperAscii == "NIM"
    EOF
    for backend in c cpp; do
      test "$("$out/bin/nim" "$backend" --hints:off -r smoke.nim)" = "$out/libexec/nim/lib"
    done
    "$out/bin/nim" doc --index:on --hints:off --outdir:html smoke.nim
    test -s html/dochack.js
    runHook postInstallCheck
  '';

  meta = {
    description = "Pedro's maintained Nim compiler and standard library";
    license = lib.licenses.mit;
    mainProgram = "nim";
    platforms = [ "x86_64-linux" ];
  };
}
