{ lib, stdenv, fetchFromGitHub, makeWrapper, nim, gitMinimal }:

let
  revision = lib.head (builtins.match ".*[[:space:]]NimbleStableCommit = \"([0-9a-f]+)\".*" (builtins.readFile ../koch.nim));
in
stdenv.mkDerivation {
  pname = "nimble";
  version = "0.28.1";
  src = fetchFromGitHub {
    owner = "nim-lang";
    repo = "nimble";
    rev = revision;
    fetchSubmodules = true;
    hash = "sha256-m7acrvS3xj/e7ewwwmSbWXjaEiriyDShw2+yZAGkFO4=";
  };

  nativeBuildInputs = [ makeWrapper ];
  strictDeps = true;
  dontConfigure = true;
  buildPhase = ''
    runHook preBuild
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    ${nim}/bin/nim c -d:release --skipUserCfg --noNimblePath \
      --parallelBuild:"$NIX_BUILD_CORES" -d:git_revision_override=${revision} \
      --out:bin/nimble src/nimble.nim
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 bin/nimble "$out/bin/nimble"
    wrapProgram "$out/bin/nimble" --suffix PATH : ${lib.makeBinPath [ nim gitMinimal ]}
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    mkdir -p "$TMPDIR/probe" "$HOME/.nimble"
    cd "$TMPDIR/probe"
    echo '[]' > "$HOME/.nimble/packages_official.json"
    cat > probe.nimble <<'EOF'
    version = "0.1.0"
    author = "test"
    description = "Compiler selection check"
    license = "MIT"
    bin = @["probe"]
    EOF
    cat > probe.nim <<'EOF'
    import std/compilesettings
    echo querySetting(SingleValueSetting.libPath)
    EOF
    "$out/bin/nimble" --offline --useSystemNim build
    test "$(./probe)" = "${nim}/libexec/nim/lib"
    "$out/bin/nimble" --version | grep -F 'git hash: ${revision}'
    runHook postInstallCheck
  '';

  meta = {
    description = "Nim package manager built with the maintained compiler";
    license = lib.licenses.bsd3;
    mainProgram = "nimble";
    platforms = nim.meta.platforms;
  };
}
