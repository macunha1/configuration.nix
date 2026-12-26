{ lib }:
{
  mkRuntimeOptions =
    { package, extraRuntimes }:
    {
      package = lib.mkOption {
        type = lib.types.package;
        default = package;
        description = "Interpreter providing the unversioned commands in the user profile.";
      };
      extraRuntimes = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        default = extraRuntimes;
        description = "Additional interpreters to expose through versioned commands only.";
      };
      tools = lib.mkOption {
        type = lib.types.attrsOf lib.types.package;
        default = { };
        description = "Named CLI packages, each built with its own runtime dependencies.";
      };
    };

  # Keep subprocesses such as npm scripts on the selected runtime as well.
  mkVersionedCommands =
    {
      pkgs,
      name,
      runtimes,
      suffix,
      commands,
    }:
    let
      packages = lib.unique runtimes;
      versions = map suffix packages;
    in
    assert lib.assertMsg (lib.allUnique versions)
      "Conflicting ${name} runtimes would install the same versioned command";
    pkgs.runCommand "${name}-versioned-commands" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
      mkdir -p "$out/bin"
      ${lib.concatMapStringsSep "\n" (runtime: ''
        for command in ${lib.escapeShellArgs commands}; do
          test -x "${runtime}/bin/$command"
          makeBinaryWrapper "${runtime}/bin/$command" "$out/bin/''${command}${suffix runtime}" \
            --prefix PATH : "${runtime}/bin"
        done
      '') packages}
    '';
}
