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
  rev = "8815db887bd3c6a078cc9bcdffacecf5f898b408";
  python = python314.pkgs;

  # Keep the upgrade local to MemPalace while nixpkgs ships Tokenizers 0.x.
  tokenizerWheels = {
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
      inherit (tokenizerWheels.${stdenv.hostPlatform.system}) platform hash;
    };
    nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ autoPatchelfHook ];
    buildInputs = lib.optionals stdenv.hostPlatform.isLinux [ stdenv.cc.cc.lib ];
    dependencies = [ python.huggingface-hub ];
    pythonImportsCheck = [ "tokenizers" ];
  };

  chromaWheels = {
    x86_64-linux = {
      platform = "manylinux_2_17_x86_64.manylinux2014_x86_64";
      hash = "sha256-zAmz33blpcs4au0nFaLuoVLjlJ+eG6k8cRlQU3d0mSk=";
    };
    aarch64-linux = {
      platform = "manylinux_2_17_aarch64.manylinux2014_aarch64";
      hash = "sha256-kZLREb1mIkFiWGeWIzPZk2mgB2mlD4svWMs4hzEnTX4=";
    };
    aarch64-darwin = {
      platform = "macosx_11_0_arm64";
      hash = "sha256-gUuclWFzd/ZQHldX1j3921VKKDp3Och7n6VzhQF05vM=";
    };
  };

  # Use Chroma's published Rust bindings with the same tokenizer as MemPalace.
  chromadb = python.buildPythonPackage rec {
    pname = "chromadb";
    version = "1.5.9";
    format = "wheel";
    src = fetchPypi {
      inherit pname version format;
      dist = "cp39";
      python = "cp39";
      abi = "abi3";
      inherit (chromaWheels.${stdenv.hostPlatform.system}) platform hash;
    };
    nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ autoPatchelfHook ];
    buildInputs = lib.optionals stdenv.hostPlatform.isLinux [ stdenv.cc.cc.lib ];
    dependencies = lib.remove python.tokenizers python.chromadb.dependencies ++ [
      python.build
      tokenizers
    ];
    # Match nixpkgs' opt-in telemetry default.
    postInstall = ''
      substituteInPlace "$out/${python314.sitePackages}/chromadb/config.py" \
        --replace-fail "anonymized_telemetry: bool = True" "anonymized_telemetry: bool = False"
    '';
    pythonImportsCheck = [
      "chromadb"
      "chromadb_rust_bindings"
    ];
  };

  mempalace = python.buildPythonPackage {
    pname = "mempalace";
    version = "3.13.0";
    pyproject = true;
    src = fetchFromGitHub {
      owner = "MemPalace";
      repo = "mempalace";
      inherit rev;
      hash = "sha256-Z5f4Z2bCNFIyZsFd9bMvixR0voTog/itke1u+OR6AFk=";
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

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME="$TMPDIR"
    ${runtime}/bin/python3 - <<'PY'
    import tempfile
    import chromadb
    from mempalace.backends.chroma import ChromaCollection

    with tempfile.TemporaryDirectory() as directory:
        assert not chromadb.config.Settings().anonymized_telemetry
        client = chromadb.PersistentClient(path=directory)
        collection = ChromaCollection(client.create_collection("smoke", embedding_function=None))
        collection.add(ids=["one"], documents=["one"], embeddings=[[1.0, 0.0]])
        client.close()
        client = chromadb.PersistentClient(path=directory)
        collection = ChromaCollection(client.get_collection("smoke", embedding_function=None))
        result = collection.query(query_embeddings=[[1.0, 0.0]], n_results=1)
        assert result.ids == [["one"]], result
        client.close()
    PY
    runHook postInstallCheck
  '';

  passthru.upstreamRev = rev;
  meta = {
    description = "Local memory search for AI agents with a CLI and MCP server";
    homepage = "https://github.com/MemPalace/mempalace";
    license = lib.licenses.mit;
    mainProgram = "mempalace";
    platforms = builtins.attrNames (builtins.intersectAttrs tokenizerWheels chromaWheels);
  };
}
