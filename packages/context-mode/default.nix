# https://github.com/mksglu/context-mode
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  fetchurl,
  makeWrapper,
  nodejs_24,
  runCommand,
}:

let
  version = "2.2.25";
  # The v2 release bundles the server and hooks. Only the v1 importer needs
  # the matching project resolver, journal and SQLite writer from source.
  source = fetchFromGitHub {
    owner = "mksglu";
    repo = "context-mode";
    tag = "v${version}";
    hash = "sha256-OFRClGbz+1LfRefupUJdwvHpQCEuKbBKBjM/8X4b/SQ=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "context-mode";
  inherit version;
  src = fetchurl {
    url = "https://registry.npmjs.org/context-mode/-/context-mode-${version}.tgz";
    hash = "sha256-dMK5llK+FJtSYoYIccLE38SYcJy8o+X6pDR4g1AORXM=";
  };
  nativeBuildInputs = [ makeWrapper ];
  dontBuild = true;
  dontPatchShebangs = true;
  installPhase = ''
    runHook preInstall
    sha256sum --quiet -c SHA256SUMS
    mkdir -p "$out/lib/context-mode"
    cp -R . "$out/lib/context-mode/"
    makeWrapper ${lib.getExe nodejs_24} "$out/bin/context-mode" \
      --add-flags "$out/lib/context-mode/cli.mjs"
    runHook postInstall
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    test "$("$out/bin/context-mode" --version)" = "${version}"
  '';

  passthru = {
    nodejs = nodejs_24;
    migrateV1 =
      runCommand "context-mode-migrate-v1-${version}" { nativeBuildInputs = [ makeWrapper ]; }
        ''
          mkdir -p "$out/lib"
          cp -R ${source}/src/core "$out/lib/"
          cp ${./migrate-v1.mjs} "$out/lib/migrate-v1.mjs"
          makeWrapper ${lib.getExe nodejs_24} "$out/bin/context-mode-migrate-v1" \
            --add-flags "$out/lib/migrate-v1.mjs"
          ${lib.getExe nodejs_24} ${./test-migration.mjs} "$out/bin/context-mode-migrate-v1"
        '';
  };

  meta = {
    description = "Context Mode MCP server, coding agent hooks and CLI";
    homepage = "https://github.com/mksglu/context-mode";
    license = lib.licenses.elastic20;
    mainProgram = "context-mode";
    platforms = lib.platforms.unix;
  };
}
