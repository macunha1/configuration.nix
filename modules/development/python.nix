# development/python.nix -- https://www.python.org/
#
# Python was the main igniter for using NixOS, the mess with minor versions
# updates breaking system dependencies, packages and creating a dependency hell
# drives me insane.

{
  config,
  lib,
  pkgs,
  isDarwin ? pkgs.stdenv.hostPlatform.isDarwin,
  ...
}:

with lib;

let
  inherit (lib.my or (import ../../lib/modules/development/language-servers.nix { inherit lib; }))
    mkLanguageServerOptions
    mkLanguageServerContribution
    ;
  inherit (lib.my or (import ../../lib/modules/development/runtimes.nix { inherit lib; }))
    mkRuntimeOptions
    mkVersionedCommands
    ;
  inherit (lib.my or (import ../../lib/generators.nix { inherit lib pkgs; }))
    shellExports
    ;

  inherit (lib.my or (import ../../lib/modules/utils.nix { inherit lib; }))
    platformEnv
    platformPackages
    ;

  xdg = (lib.my or (import ../../lib/paths.nix { inherit lib; })).xdgPaths {
    inherit config isDarwin;
  };

  pythonPackageManagers = {
    inherit (pkgs) uv;
  };

  pythonPackageManagerPackage =
    pythonPackageManagers.${config.modules.development.python.packageManager};

  # Use the pip wheel shipped with each CPython. The unbundled nixpkgs pip
  # depends on packages that do not yet support every interpreter here.
  pythonEnvironment =
    python:
    python.withPackages (
      ps:
      let
        bundledPip = ps.toPythonModule (
          pkgs.runCommand "pip-${python.name}" { } ''
            ${python.interpreter} -Im ensurepip --default-pip --root "$TMPDIR/root"
            mv "$TMPDIR/root${python}" "$out"
          ''
        );
      in
      # CPython through 3.11 already installs setuptools with ensurepip.
      optional (versionAtLeast python.pythonVersion "3.12") ps.setuptools ++ [ bundledPip ]
    );

  defaultPython = pythonEnvironment config.modules.development.python.package // {
    # Sphinx runs from the CPython source root instead of Doc/.
    doc = config.modules.development.python.package.doc.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace Doc/conf.py \
          --replace-quiet 'tools/static/search_scorer.js' "$PWD/Doc/tools/static/search_scorer.js"
      '';
    });
  };

  # The default environment already supplies python3.x and pip3.x.
  versionedPython = mkVersionedCommands {
    inherit pkgs;
    name = "python";
    runtimes = map pythonEnvironment (
      remove config.modules.development.python.package config.modules.development.python.extraRuntimes
    );
    suffix = runtime: runtime.pythonVersion;
    commands = [
      "python"
      "pip"
    ];
  };

  # XDG-compliant Python paths; concrete on Darwin, shell-expanded on Linux.
  pythonEnvVars = {
    PYTHONSTARTUP = xdg.concrete.config "python/pythonrc";
    PYTHON_EGG_CACHE = xdg.concrete.cache "python-eggs";
    FLAKE8_CONFIG_FILE = xdg.concrete.config "flake8";
    PIP_CONFIG_FILE = xdg.concrete.config "pip/pip.conf";
    PIP_LOG_FILE = xdg.concrete.data "pip/log";
  };

  # Shell aliases - identical on both platforms; only the option name differs.
  pythonAliases = {
    python = "python3";
    py = "python";
    py2 = "python2";
    py3 = "python3";
  };
in
{
  options.modules.development.python =
    mkRuntimeOptions {
      package = pkgs.python316;
      extraRuntimes = [
        pkgs.python314
        pkgs.python315
      ];
    }
    // {
      enable = mkOption {
        type = types.bool;
        default = true;
      };

      packageManager = mkOption {
        type = types.enum (attrNames pythonPackageManagers);
        default = "uv";
        description = "Python package and tool manager to install.";
      };

      packageManagerCommand = mkOption {
        type = types.str;
        default = config.modules.development.python.packageManager;
        description = "Command used to run the configured Python package manager.";
      };

      packageManagerRunCommand = mkOption {
        type = types.str;
        default = "${config.modules.development.python.packageManagerCommand} tool run";
        description = "Command used to run tools with the configured Python package manager.";
      };

      languageServer = mkLanguageServerOptions {
        config = config.modules.development.python.languageServer;
        package = pkgs.zuban;
        arguments = [ "server" ];
        runtimePackages = [ config.modules.development.python.package ];
        environment = pythonEnvVars;
        adapter = "generic";
        extensions = [
          ".py"
          ".pyi"
        ];
        languageId = "python";
      };
    };

  config = mkIf config.modules.development.python.enable (mkMerge [
    {
      modules.development.python.tools = {
        pytest = mkDefault pkgs.python314Packages.pytest;
        autopep8 = mkDefault pkgs.python314Packages.autopep8;
        flake8 = mkDefault pkgs.python314Packages.flake8;
      };
    }

    (platformPackages {
      inherit isDarwin;
      packages = [
        defaultPython
        versionedPython
        pythonPackageManagerPackage
      ]
      ++ attrValues config.modules.development.python.tools;
    })

    (platformEnv {
      inherit config isDarwin;
      inherit shellExports;
      envVars = pythonEnvVars;
      target = "both";
    })

    (mkIf config.modules.development.python.languageServer.enable (mkLanguageServerContribution {
      inherit isDarwin;
      name = "python";
      server = config.modules.development.python.languageServer;
    }))

    (optionalAttrs (!isDarwin) {
      environment.shellAliases = pythonAliases;
    })

    (optionalAttrs isDarwin {
      modules.shell.zsh.aliases = pythonAliases;
    })
  ]);
}
