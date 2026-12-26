# development/node.nix -- https://nodejs.org/en/
#
# JavaScript everywhere. The V8 runtime that escaped the browser.
#
# Bun package-manager support is gated by modules.development.node.bun.enable.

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
  # Some standalone evaluations pass plain nixpkgs.lib, so lib.my may be absent.
  # Import the generator directly in that case.
  inherit (lib.my or (import ../../lib/generators.nix { inherit lib pkgs; }))
    generatedFileWarning
    shellExports
    ;

  inherit (lib.my or (import ../../lib/modules/utils.nix { inherit lib; }))
    platformEnv
    platformPackages
    platformPath
    ;

  xdg = (lib.my or (import ../../lib/paths.nix { inherit lib; })).xdgPaths {
    inherit config isDarwin;
  };

  versionedNode = mkVersionedCommands {
    inherit pkgs;
    name = "node";
    runtimes = [
      config.modules.development.node.package
    ]
    ++ config.modules.development.node.extraRuntimes;
    suffix = runtime: versions.major runtime.version;
    commands = [
      "node"
      "npm"
      "npx"
    ];
  };

  bunPackages = with pkgs; [
    bun # JavaScript runtime, package manager, bundler, and test runner
  ];

  # XDG-compliant npm paths; concrete on Darwin, shell-expanded on Linux.
  nodeEnvVars = {
    NPM_CONFIG_USERCONFIG = xdg.concrete.config "npm/config";
    NPM_CONFIG_CACHE = xdg.concrete.cache "npm/cache";
    NPM_CONFIG_PREFIX = xdg.concrete.data "npm"; # global install target
    NODE_REPL_HISTORY = xdg.concrete.config "node/repl_history";
  };

  # XDG-compliant Bun paths; concrete on Darwin, shell-expanded on Linux.
  bunEnvVars = {
    BUN_INSTALL = xdg.concrete.data "bun";
    BUN_INSTALL_GLOBAL_DIR = xdg.concrete.data "bun/install/global";
    BUN_INSTALL_BIN = xdg.concrete.data "bun/bin";
    BUN_INSTALL_CACHE_DIR = xdg.concrete.cache "bun/install/cache";
  };

  # npm config file - same content on both platforms; only the option differs.
  npmConfigText = ''
    ${generatedFileWarning { file = ./node.nix; }}
    cache=''${XDG_CACHE_HOME}/npm/cache
    prefix=''${XDG_DATA_HOME}/npm
  '';
in
{
  options.modules.development.node =
    mkRuntimeOptions {
      package = pkgs.nodejs_latest;
      extraRuntimes = [
        pkgs.nodejs_24
        pkgs.nodejs_26
      ];
    }
    // {
      enable = mkOption {
        type = types.bool;
        default = false;
      };

      languageServer = mkLanguageServerOptions {
        config = config.modules.development.node.languageServer;
        package = pkgs.javascript-typescript-langserver;
        command = [
          "${config.modules.development.node.languageServer.package}/bin/javascript-typescript-stdio"
        ]
        ++ config.modules.development.node.languageServer.arguments;
        # The server is built by nixpkgs with its default Node.js.
        runtimePackages = [ pkgs.nodejs ];
        environment = nodeEnvVars;
        adapter = "generic";
        languageId = "typescript";
        extensions = [
          ".ts"
          ".tsx"
          ".js"
          ".jsx"
          ".mjs"
          ".cjs"
        ];
      };

      includeBinToPath = mkOption {
        type = types.bool;
        default = false;
      };

      bun = {
        enable = mkOption {
          type = types.bool;
          default = true;
        };
      };
    };

  config = mkMerge [
    (mkIf config.modules.development.node.enable (mkMerge [
      (platformPackages {
        inherit isDarwin;
        packages = [
          config.modules.development.node.package
          versionedNode
        ]
        ++ attrValues config.modules.development.node.tools;
      })

      (platformEnv {
        inherit config isDarwin;
        inherit shellExports;
        envVars = nodeEnvVars;
        target = "both";
      })

      (optionalAttrs (!isDarwin) {
        home.configFile."npm/config".text = npmConfigText;
      })

      (optionalAttrs isDarwin {
        xdg.configFile."npm/config".text = npmConfigText;
      })
    ]))

    (mkIf
      (config.modules.development.node.enable && config.modules.development.node.languageServer.enable)
      (mkLanguageServerContribution {
        inherit isDarwin;
        name = "typescript";
        server = config.modules.development.node.languageServer;
      })
    )

    (mkIf
      (
        config.modules.development.node.enable
        && config.modules.development.node.includeBinToPath
        && config.modules.development.node.bun.enable
      )
      (platformPath {
        inherit config isDarwin;
        paths = [ (xdg.concrete.data "bun/bin") ];
        target = "both";
      })
    )

    (mkIf (config.modules.development.node.enable && config.modules.development.node.bun.enable)
      (mkMerge [
        (platformPackages {
          inherit isDarwin;
          packages = bunPackages;
        })

        (platformEnv {
          inherit config isDarwin;
          inherit shellExports;
          envVars = bunEnvVars;
          target = "both";
        })
      ])
    )
  ];
}
