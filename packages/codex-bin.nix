{
  lib,
  stdenv,
  fetchurl,
  installShellFiles,
  patchelf,
  zstd,
}:

let
  version = "0.179.0";
  releases = {
    x86_64-linux = {
      target = "x86_64-unknown-linux-musl";
      hash = "sha256-2vAqw0F3XH8IBI03Dqf2XXyfrqxPa4iCelz1vVen4ck=";
    };
    aarch64-linux = {
      target = "aarch64-unknown-linux-musl";
      hash = "sha256-zWz5JNAPMrSOwD11YCDit/yG1syioUdLdob2Jh0HV2M=";
    };
    aarch64-darwin = {
      target = "aarch64-apple-darwin";
      hash = "sha256-I4thi50G8Ona/RPcp68yL/KKDwd27GmLZvBhxz/qKsg=";
    };
  };
  release = releases.${stdenv.hostPlatform.system};
in
stdenv.mkDerivation {
  pname = "codex";
  inherit version;
  src = fetchurl {
    url = "https://github.com/openai/codex/releases/download/rust-v${version}/codex-package-${release.target}.tar.zst";
    inherit (release) hash;
  };

  nativeBuildInputs = [
    installShellFiles
    zstd
  ]
  ++ lib.optional stdenv.hostPlatform.isLinux patchelf;
  dontUnpack = true;
  dontFixup = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    tar -xf "$src" -C "$out"
    ${lib.optionalString stdenv.hostPlatform.isLinux ''
      # The voice helper uses glibc even in the musl bundle. Its manifest
      # records the binary hash, which changes when we set the NixOS loader.
      voice_dir="$out/codex-resources/voice"
      voice_host="$voice_dir/bin/codex-voice-host"
      original_hash=$(sha256sum "$voice_host" | cut -d' ' -f1)
      patchelf --set-interpreter "${stdenv.cc.bintools.dynamicLinker}" "$voice_host"
      substituteInPlace "$voice_dir/manifest.json" \
        --replace-fail "$original_hash" "$(sha256sum "$voice_host" | cut -d' ' -f1)"
    ''}
    ${lib.optionalString (stdenv.buildPlatform.canExecute stdenv.hostPlatform) ''
      installShellCompletion --cmd codex \
        --bash <("$out/bin/codex" completion bash) \
        --fish <("$out/bin/codex" completion fish) \
        --zsh <("$out/bin/codex" completion zsh)
    ''}
    runHook postInstall
  '';

  meta = {
    description = "OpenAI Codex CLI with its bundled runtime";
    homepage = "https://github.com/openai/codex";
    license = lib.licenses.asl20;
    mainProgram = "codex";
    platforms = builtins.attrNames releases;
  };
}
