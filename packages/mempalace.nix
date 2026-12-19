# packages/mempalace -- https://github.com/MemPalace/mempalace
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchFromGitHub,
  fetchPypi,
  autoPatchelfHook,
  python314,
}:
let
  # Upstream develop includes the Tokenizers 1.x adapter from #3185.
  rev = "ad43de98eaab4e837d9f0c0507cbd11504ed928e";
  python = python314.pkgs;

  # Keep the upgrade local to MemPalace while nixpkgs ships Tokenizers 0.x.
  wheels = {
    x86_64-linux = {
      platform = "manylinux2014_x86_64.manylinux_2_17_x86_64";
      hash = "sha256-GOh6ki8QmVGaA8cqUVyXmN/czj2cvZ5NZfRFnZWGSd0=";
    };
    aarch64-linux = {
      platform = "manylinux2014_aarch64.manylinux_2_17_aarch64";
      hash = "sha256-C6hPwRtoEY8yiETZncZn+/F/qLiEscUt8Z7dnVm/Dws=";
    };
    aarch64-darwin = {
      platform = "macosx_11_0_arm64";
      hash = "sha256-vKBtq7+gaW/1vjq/igxLE1FgNLTWMmpTrGT3Q5kGBes=";
    };
  };

  tokenizers = python.buildPythonPackage rec {
    pname = "tokenizers";
    version = "1.0.0";
    format = "wheel";
    src = fetchPypi {
      inherit pname version format;
      dist = "cp311";
      python = "cp311";
      abi = "abi3";
      inherit (wheels.${stdenv.hostPlatform.system}) platform hash;
    };
    nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ autoPatchelfHook ];
    buildInputs = lib.optionals stdenv.hostPlatform.isLinux [ stdenv.cc.cc.lib ];
    dependencies = [ python.huggingface-hub ];
    pythonImportsCheck = [ "tokenizers" ];
  };

  # Reuse the nixpkgs-built Rust extension and give Chroma the same tokenizer.
  chromadb = python.buildPythonPackage {
    inherit (python.chromadb) pname version;
    format = "wheel";
    src = python.chromadb.dist;
    unpackPhase = ''
      mkdir dist
      cp "$src"/*.whl dist/
    '';
    dependencies = lib.remove python.tokenizers python.chromadb.dependencies ++ [ tokenizers ];
    pythonImportsCheck = [ "chromadb" ];
  };

  mempalace = python.buildPythonPackage {
    pname = "mempalace";
    version = "3.12.0";
    pyproject = true;
    src = fetchFromGitHub {
      owner = "MemPalace";
      repo = "mempalace";
      inherit rev;
      hash = "sha256-LgrDHpcuclj2YbqTBqPwdx/86IfS2bQO3kndhcGhbBM=";
    };
    build-system = [ python.hatchling ];
    dependencies = [
      chromadb
      python.huggingface-hub
      python.numpy
      python.python-dateutil
      python.pyyaml
      tokenizers
    ];
    nativeCheckInputs = [ python.pytestCheckHook ];
    # MemPalace deliberately strips inherited PYTHONPATH entries on import.
    preCheck = ''
      export NIX_PYTHONPATH="$PYTHONPATH"
      export PYTHONPATH=""
    '';
    pytestFlags = [ "--noconftest" ];
    enabledTestPaths = [ "tests/test_embedding_tokenizer_compat.py" ];
    pythonImportsCheck = [
      "mempalace.cli"
      "mempalace.mcp_proxy"
    ];
  };

  # Hooks and the daemon start child processes through sys.executable.
  runtime = python314.withPackages (_: [ mempalace ]);
in
stdenvNoCC.mkDerivation {
  inherit (mempalace) pname src;
  version = "develop-${builtins.substring 0 7 rev}";
  dontUnpack = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    ln -s ${runtime}/bin/mempalace{,-mcp,-light-mcp} "$out/bin/"
    runHook postInstall
  '';

  passthru.upstreamRev = rev;
  meta = {
    description = "Local memory search for AI agents with a CLI and MCP server";
    homepage = "https://github.com/MemPalace/mempalace";
    license = lib.licenses.mit;
    mainProgram = "mempalace";
    platforms = builtins.attrNames wheels;
  };
}
