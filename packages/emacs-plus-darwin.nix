# packages/emacs-plus-darwin.nix -- https://github.com/d12frosted/homebrew-emacs-plus
#
# Pre-built macOS Emacs+ app bundle from upstream release artifacts.
# Nix owns its runtime dependencies so the integration stays self-contained.

{
  gcc,
  lib,
  pkgs,
  stdenvNoCC,
  fetchurl,
  unzip,
  makeWrapper,
  darwinMajorVersion ? (if stdenvNoCC.hostPlatform.isAarch64 then "26" else "15"),
}:

let
  # Some standalone evaluations pass plain nixpkgs.lib, so lib.my may be absent.
  # Import the generator directly in that case.
  inherit (lib.my or (import ../lib/generators.nix { inherit lib pkgs; }))
    generatedFileWarning
    ;

  emacsVersion = "30.2";
  buildNumber = "292";
  version = "${emacsVersion}-${buildNumber}";

  platform =
    {
      x86_64-darwin = {
        name = "x86_64-15";
        hash = "sha256-bwpkp/xp61oWj3Mwn7IHoXIVZ8DiuUViKgpAf/At0Mo=";
      };
      "aarch64-darwin-26" = {
        name = "arm64-26";
        hash = "sha256-mzSwq4Hqfcm7pEOp5odwsEg8zWGBkgOifXV36UDzsmI=";
      };
      "aarch64-darwin-15" = {
        name = "arm64-15";
        hash = "sha256-ya1VoG1xWmkdoB8mQ6sp6QTp1AG1W9e745DnMGlb5kk=";
      };
      "aarch64-darwin-14" = {
        name = "arm64-14";
        hash = "sha256-O1Uo5sjc+8zNGKInpxOYgZoPr++VzLk5hwSNbtf/3tE=";
      };
    }
    .${
      if stdenvNoCC.hostPlatform.system == "aarch64-darwin" then
        "${stdenvNoCC.hostPlatform.system}-${darwinMajorVersion}"
      else
        stdenvNoCC.hostPlatform.system
    }
      or (throw "Unsupported Emacs+ Darwin platform: ${stdenvNoCC.hostPlatform.system} macOS ${darwinMajorVersion}");
in
stdenvNoCC.mkDerivation {
  pname = "emacs-plus-darwin";
  inherit version;

  src = fetchurl {
    url = "https://github.com/d12frosted/homebrew-emacs-plus/releases/download/cask-30-${buildNumber}/emacs-plus-${emacsVersion}-${platform.name}.zip";
    inherit (platform) hash;
  };

  nativeBuildInputs = [
    unzip
    makeWrapper
  ];

  sourceRoot = ".";
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/Applications" "$out/bin" "$out/share/man/man1"
    cp -R "Emacs.app" "$out/Applications/"
    cp -R "Emacs Client.app" "$out/Applications/"

    # The bundled libgccjit needs GCC's Darwin runtime library. Resolve it from
    # the Nix toolchain so native compilation does not depend on Homebrew.
    makeWrapper "$out/Applications/Emacs.app/Contents/MacOS/Emacs" "$out/bin/emacs" \
      --run ${
        lib.escapeShellArg (generatedFileWarning {
          file = ./emacs-plus-darwin.nix;
        })
      } \
      --prefix PATH : "${lib.makeBinPath [ gcc ]}:/usr/bin:/bin" \
      --run 'emacsGccRuntime="$("${lib.getExe gcc}" -print-file-name=libemutls_w.a 2>/dev/null || true)"; if [ -f "$emacsGccRuntime" ]; then export LIBRARY_PATH="''${emacsGccRuntime%/*}''${LIBRARY_PATH:+:$LIBRARY_PATH}"; fi; unset emacsGccRuntime'
    ln -s "$out/Applications/Emacs.app/Contents/MacOS/bin/emacsclient" "$out/bin/emacsclient"
    ln -s "$out/Applications/Emacs.app/Contents/MacOS/bin/ebrowse" "$out/bin/ebrowse"
    ln -s "$out/Applications/Emacs.app/Contents/MacOS/bin/etags" "$out/bin/etags"
    ln -s "$out/Applications/Emacs.app/Contents/MacOS/bin/ctags" "$out/bin/emacs-ctags"

    ln -s "$out/Applications/Emacs.app/Contents/Resources/man/man1/emacs.1" "$out/share/man/man1/emacs.1"
    ln -s "$out/Applications/Emacs.app/Contents/Resources/man/man1/emacsclient.1" "$out/share/man/man1/emacsclient.1"
    ln -s "$out/Applications/Emacs.app/Contents/Resources/man/man1/ebrowse.1" "$out/share/man/man1/ebrowse.1"
    ln -s "$out/Applications/Emacs.app/Contents/Resources/man/man1/etags.1" "$out/share/man/man1/etags.1"

    runHook postInstall
  '';

  passthru = {
    inherit
      buildNumber
      darwinMajorVersion
      emacsVersion
      ;
    cask = "d12frosted/emacs-plus/emacs-plus-app";
  };

  meta = {
    description = "Pre-built Darwin-only Emacs+ app bundle with native compilation";
    homepage = "https://github.com/d12frosted/homebrew-emacs-plus";
    license = lib.licenses.gpl3Plus;
    mainProgram = "emacs";
    platforms = [
      "x86_64-darwin"
      "aarch64-darwin"
    ];
  };
}
