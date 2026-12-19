# agents/mcp/mempalace.nix -- https://github.com/MemPalace/mempalace
#
# Local-first AI memory exposed as an MCP server.

{
  config,
  lib,
  pkgs,
  isDarwin ? pkgs.stdenv.hostPlatform.isDarwin,
  ...
}:

with lib;

let
  inherit (lib.my or (import ../../../lib/generators.nix { inherit lib pkgs; }))
    shellExports
    ;

  inherit (lib.my or (import ../../../lib/modules/utils.nix { inherit lib; }))
    platformEnv
    platformPackages
    ;

  inherit (lib.my or (import ../../../lib/modules/agents/integrations.nix { inherit lib; }))
    mkCommandHook
    ;

  xdg = (lib.my or (import ../../../lib/paths.nix { inherit lib; })).xdgPaths {
    inherit config isDarwin;
  };

  mempalaceCli = getExe' config.modules.agents.mcp.mempalace.package "mempalace";

  mempalaceHome =
    { config, lib, ... }:
    let
      configHome = "${config.xdg.configHome}/mempalace";
    in
    {
      # Hook state and locks still use ~/.mempalace even with XDG configuration.
      home.file.".mempalace".source = config.lib.file.mkOutOfStoreSymlink configHome;
      home.activation.prepareMempalace = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${pkgs.coreutils}/bin/install -d -m 0700 ${escapeShellArg configHome}
      '';
    };

  mempalaceEnvVars = {
    MEMPALACE_PALACE_PATH = config.modules.agents.mcp.mempalace.palacePath;
  };

  mempalaceSessionEndHook =
    agent: harness:
    pkgs.writeShellScript "mempalace-${agent}-session-end-hook" ''
      payload="$(${pkgs.coreutils}/bin/cat)"
      (
        ${pkgs.coreutils}/bin/printf '%s' "$payload" \
          | ${mempalaceCli} hook run --hook session-end --harness ${harness}
      ) >/dev/null 2>&1 </dev/null &
      disown 2>/dev/null || true
      ${pkgs.coreutils}/bin/printf '{}'
    '';

  mempalaceHooks =
    {
      agent,
      harness,
      sessionEndTimeout,
    }:
    {
      Stop = [
        {
          hooks = [
            (mkCommandHook "${mempalaceCli} hook run --hook stop --harness ${harness}" 30)
          ];
        }
      ];
      SessionEnd = [
        {
          hooks = [
            (mkCommandHook "${mempalaceSessionEndHook agent harness}" sessionEndTimeout)
          ];
        }
      ];
      PreCompact = [
        {
          hooks = [
            (mkCommandHook "${mempalaceCli} hook run --hook precompact --harness ${harness}" 90)
          ];
        }
      ];
    };
in
{
  options.modules.agents.mcp.mempalace = {
    enable = mkOption {
      type = types.bool;
      default = false;
    };

    package = mkOption {
      type = types.package;
      default = pkgs.my.mempalace;
      description = "MemPalace package providing the CLI, hooks and MCP server.";
    };

    palacePath = mkOption {
      type = with types; either str path;
      default = xdg.concrete.data "mempalace/palace";
      description = "MemPalace data directory.";
    };
  };

  config = mkIf config.modules.agents.mcp.mempalace.enable (mkMerge [
    {
      modules.agents.integrations = {
        mcpServers.mempalace = {
          command = getExe' config.modules.agents.mcp.mempalace.package "mempalace-mcp";
          env = mempalaceEnvVars;
          agents.codex.settings = {
            required = false;
            startup_timeout_sec = 60;
          };
        };

        hooks = {
          claude = mempalaceHooks {
            agent = "claude";
            harness = "claude-code";
            sessionEndTimeout = 10;
          };
          codex = mempalaceHooks {
            agent = "codex";
            harness = "codex";
            sessionEndTimeout = 3;
          };
        };
      };
    }

    (
      if isDarwin then
        mempalaceHome { inherit config lib; }
      else
        {
          home-manager.users.${config.user.name} = mempalaceHome;
        }
    )

    (platformPackages {
      inherit isDarwin;
      packages = [ config.modules.agents.mcp.mempalace.package ];
    })

    (platformEnv {
      inherit config isDarwin;
      inherit shellExports;
      envVars = mempalaceEnvVars;
      target = "both";
    })
  ]);
}
