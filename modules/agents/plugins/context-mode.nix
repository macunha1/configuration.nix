# agents/plugins/context-mode.nix -- https://github.com/mksglu/context-mode
#
# Context-window optimization plugin and MCP server for coding agents.
#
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

  contextModePackage = config.modules.agents.plugins.context-mode.package;
  contextModeNode = getExe contextModePackage.nodejs;
  contextModeRoot = "${contextModePackage}/lib/context-mode";

  # v1 appended "context-mode" to DATA_DIR. v2 uses it verbatim. Keep the
  # original sessions/ and content/ available to running v1 clients and rollback.
  contextModeEnvVars = {
    CONTEXT_MODE_DATA_DIR = "${toString config.modules.agents.plugins.context-mode.storageHome}/v2";
  };

  # Older clients also wrote to the default agent homes, sometimes splitting
  # session and content databases between the default and XDG locations.
  homeDirectory =
    if isDarwin then config.home.homeDirectory else config.users.users.${config.user.name}.home;
  legacyHomes = unique (
    [ (toString config.modules.agents.plugins.context-mode.storageHome) ]
    ++ optionals config.modules.agents.code.codex.enable [
      "${toString config.modules.agents.code.codex.configHome}/context-mode"
      "${homeDirectory}/.codex/context-mode"
    ]
    ++ optionals config.modules.agents.code.claude.enable [
      "${toString config.modules.agents.code.claude.configHome}/context-mode"
      "${homeDirectory}/.claude/context-mode"
    ]
  );

  # Match the release's hooks/{claude-code,codex}.json. v2 reads the event
  # from stdin and handles compaction through SessionStart.
  claudeTools = "Bash|PowerShell|Read|Grep|WebFetch|Write|Edit|NotebookEdit|mcp__plugin_context-mode_context-mode__ctx_.*";
  contextModeAgents = {
    claude = {
      id = "claude-code";
      matcher = "^(${claudeTools})$";
      postMatcher = "^(${claudeTools}|mcp__.*)$";
    };
    codex = {
      id = "codex";
      matcher = "^(Bash|apply_patch|mcp__context_mode__ctx_.*)$";
    };
  };

  contextModeHooks =
    agentName: agent:
    let
      # Hooks do not inherit the MCP server's environment.
      command = escapeShellArgs [
        "${pkgs.coreutils}/bin/env"
        "CONTEXT_MODE_DATA_DIR=${contextModeEnvVars.CONTEXT_MODE_DATA_DIR}"
        contextModeNode
        "${contextModeRoot}/hook.mjs"
        "--agent"
        agent.id
      ];
      hook = matcher: [
        {
          inherit matcher;
          hooks = [ (mkCommandHook command 5) ];
        }
      ];
    in
    {
      SessionStart = hook null;
      UserPromptSubmit = hook null;
      PreToolUse = hook agent.matcher;
      PostToolUse = hook (agent.postMatcher or agent.matcher);
    }
    // optionalAttrs (agentName == "claude") {
      PostToolUseFailure = hook agent.postMatcher;
    };

  contextModeHome =
    { lib, ... }:
    {
      home.activation.migrateContextMode = lib.hm.dag.entryAfter [ "writeBoundary" ] (
        concatMapStringsSep "\n" (legacyHome: ''
          run ${contextModePackage.migrateV1}/bin/context-mode-migrate-v1 \
            ${escapeShellArg legacyHome} ${escapeShellArg contextModeEnvVars.CONTEXT_MODE_DATA_DIR} \
            ${escapeShellArgs (remove legacyHome legacyHomes)}
        '') legacyHomes
      );
    };
in
{
  options.modules.agents.plugins.context-mode = {
    enable = mkOption {
      type = types.bool;
      default = false;
    };

    package = mkOption {
      type = types.package;
      default = pkgs.my.context-mode;
      description = "Context Mode package providing the CLI, agent bundles and v1 importer.";
    };

    storageHome = mkOption {
      type = with types; either str path;
      default = xdg.concrete.config "agents/context-mode";
      description = "Shared Context Mode storage directory. v2 data lives in its v2 subdirectory.";
    };
  };

  config = mkIf config.modules.agents.plugins.context-mode.enable (mkMerge [
    {
      modules.development.python.enable = true;

      modules.agents.integrations = {
        # Claude can also invoke search.mjs from Bash, outside the MCP server.
        launcherEnv.claude = contextModeEnvVars;

        mcpServers.context-mode = {
          command = contextModeNode;
          env = contextModeEnvVars;
          agents = mapAttrs (
            agentName: agent:
            {
              settings.args = [
                "${contextModeRoot}/server.mjs"
                "--agent"
                agent.id
              ];
            }
            // optionalAttrs (agentName == "claude") {
              name = "plugin_context-mode_context-mode";
            }
          ) contextModeAgents;
        };

        hooks = mapAttrs contextModeHooks contextModeAgents;
      };
    }

    (
      if isDarwin then
        contextModeHome { inherit lib; }
      else
        {
          home-manager.users.${config.user.name} = contextModeHome;
        }
    )

    (platformPackages {
      inherit isDarwin;
      packages = [ contextModePackage ];
    })

    (platformEnv {
      inherit config isDarwin;
      inherit shellExports;
      envVars = contextModeEnvVars // {
        # Keep v1 hooks on the shared store until the last old client exits.
        CONTEXT_MODE_DIR = toString config.modules.agents.plugins.context-mode.storageHome;
      };
      target = "both";
    })
  ]);
}
