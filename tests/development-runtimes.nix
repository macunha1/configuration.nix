{
  lib,
  pkgs,
  config,
}:
let
  inherit (config.modules.development) python node;
  packages =
    if pkgs.stdenv.hostPlatform.isDarwin then
      config.home.packages
    else
      config.users.users.${config.user.name}.packages;

  # Merge the actual profile contributions to catch colliding command names.
  profile = pkgs.buildEnv {
    name = "development-runtime-profile";
    paths = builtins.filter (
      pkg:
      builtins.elem (lib.getName pkg) [
        "python3"
        "python-versioned-commands"
        "pytest"
        "nodejs"
        "node-versioned-commands"
      ]
    ) packages;
    pathsToLink = [ "/bin" ];
  };
in
pkgs.runCommand "development-runtime-checks" { } ''
  export HOME="$TMPDIR"
  export PATH="${profile}/bin:$PATH"
  ${lib.optionalString python.enable ''
    check_python_pip() {
      local pip_version
      pip_version=$("$1" -m pip --version)
      test -n "$pip_version"
      test "$pip_version" = "$("$2" --version)"
    }
    test "$(python -V)" = "Python ${python.package.version}"
    test "$(python3 -V)" = "$(python -V)"
    check_python_pip python pip
    check_python_pip python3 pip3
    ${lib.concatMapStringsSep "\n" (runtime: ''
      test "$(python${runtime.pythonVersion} -V)" = "Python ${runtime.version}"
      check_python_pip python${runtime.pythonVersion} pip${runtime.pythonVersion}
    '') ([ python.package ] ++ python.extraRuntimes)}

    cat >test_tool.py <<'PY'
    import sys

    def test_pytest_interpreter():
        assert sys.version.split()[0] == "${python.tools.pytest.pythonModule.version}"
    PY
    pytest -q test_tool.py
  ''}

  ${lib.optionalString node.enable ''
    export npm_config_offline=true
    export npm_config_script_shell=${pkgs.runtimeShell}
    echo '{"scripts":{"runtime":"node -p process.version"}}' >package.json
    test "$(node -v)" = "v${node.package.version}"
    test "$(npm run --silent runtime)" = "$(node -v)"
    test "$(npx --version)" = "$(npm --version)"
    ${lib.concatMapStringsSep "\n" (
      runtime:
      let
        major = lib.versions.major runtime.version;
      in
      ''
        test "$(node${major} -v)" = "v${runtime.version}"
        test "$(npm${major} run --silent runtime)" = "v${runtime.version}"
        test "$(npx${major} --version)" = "$(npm${major} --version)"
      ''
    ) ([ node.package ] ++ node.extraRuntimes)}
  ''}
  touch "$out"
''
