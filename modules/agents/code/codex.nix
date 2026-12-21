# agents/codex.nix -- https://github.com/openai/codex
#
# OpenAI Codex command-line coding agent.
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
    generatedFileWarning
    shellExports
    ;

  inherit (lib.my or (import ../../../lib/modules/utils.nix { inherit lib; }))
    platformEnv
    platformPackages
    ;

  inherit (lib.my or (import ../../../lib/modules/agents/integrations.nix { inherit lib; }))
    renderAgentHooks
    renderMcpServers
    ;

  xdg = (lib.my or (import ../../../lib/paths.nix { inherit lib; })).xdgPaths {
    inherit config isDarwin;
  };

  homeManagerConfig = if isDarwin then config else config.home-manager.users.${config.user.name};
  codexCli = config.modules.agents.code.codex.package;

  codexConfigHome =
    replaceStrings
      [
        "$XDG_CACHE_HOME"
        "$XDG_CONFIG_HOME"
        "$XDG_DATA_HOME"
        "$XDG_STATE_HOME"
      ]
      [
        (toString homeManagerConfig.xdg.cacheHome)
        (toString homeManagerConfig.xdg.configHome)
        (toString homeManagerConfig.xdg.dataHome)
        (toString homeManagerConfig.xdg.stateHome)
      ]
      (toString config.modules.agents.code.codex.configHome);

  codexConfigHomeRelative = removePrefix "${toString homeManagerConfig.home.homeDirectory}/" codexConfigHome;

  # A selected profile is also Codex's persistence target. Keep managed defaults
  # in session flags so trust decisions and TUI changes go to writable config.toml.
  # These settings outrank project config; caller-supplied CLI overrides win.
  codexConfigWrapper = pkgs.writeShellScript "codex-with-managed-config" ''
    set -e

    codex_command=""
    debug_prompt_input=false

    for argument in "$@"; do
      case "$argument" in
        -p|--profile|--profile=*)
          exec ${codexCli}/bin/codex "$@"
          ;;
        -h|--help|-V|--version)
          exec ${codexCli}/bin/codex "$@"
          ;;
        prompt-input)
          debug_prompt_input=true
          ;;
        agents|exec|review|login|logout|mcp|plugin|app-server|remote-control|app|completion|update|doctor|debug|apply|resume|queue|archive|delete|unarchive|fork|cloud|exec-server|features|help|sandbox)
          if [[ -z "$codex_command" ]]; then
            codex_command="$argument"
          fi
          ;;
      esac
    done

    case "$codex_command" in
      login|logout|plugin|app-server|remote-control|app|completion|update|doctor|apply|cloud|exec-server|features|help|agents)
        exec ${codexCli}/bin/codex "$@"
        ;;
      debug)
        if [[ "$debug_prompt_input" != true ]]; then
          exec ${codexCli}/bin/codex "$@"
        fi
        ;;
    esac

    exec ${codexCli}/bin/codex ${escapeShellArgs codexConfigOverrides} "$@"
  '';

  codexPackage = pkgs.symlinkJoin {
    name = "codex-${codexCli.version}-nix-managed";
    paths = [ codexCli ];
    postBuild = ''
      ln -sfn ${codexConfigWrapper} "$out/bin/codex"
    '';
  };

  codexPackages = [ (if isDarwin then codexPackage else codexCli) ];

  codexEnvVars = {
    CODEX_HOME = config.modules.agents.code.codex.configHome;
  };

  codexHooks = renderAgentHooks {
    inherit config;
    agent = "codex";
  };

  codexMcpServers = renderMcpServers {
    inherit config;
    agent = "codex";
  };

  # Codex treats session-flag hooks as user hooks, so they require an exact trust
  # hash even though Nix owns the flags. Pre-trust only the generated hook
  # definitions; changing a command, matcher, timeout, or list position changes
  # the corresponding hash and makes Codex request review again.
  codexHookEventNames = {
    PreToolUse = "pre_tool_use";
    PermissionRequest = "permission_request";
    PostToolUse = "post_tool_use";
    PreCompact = "pre_compact";
    PostCompact = "post_compact";
    SessionStart = "session_start";
    SessionEnd = "session_end";
    UserPromptSubmit = "user_prompt_submit";
    SubagentStart = "subagent_start";
    SubagentStop = "subagent_stop";
    Stop = "stop";
    Interrupt = "interrupt";
  };

  codexMatcherEvents = [
    "PreToolUse"
    "PermissionRequest"
    "PostToolUse"
    "PreCompact"
    "PostCompact"
    "SessionStart"
    "SessionEnd"
    "SubagentStart"
    "SubagentStop"
  ];

  codexHookTrust = listToAttrs (
    flatten (
      mapAttrsToList (
        event: groups:
        flatten (
          imap0 (
            groupIndex: group:
            imap0 (
              handlerIndex: hook:
              let
                eventName = codexHookEventNames.${event};
                identity = {
                  event_name = eventName;
                  hooks = [
                    (hook // { async = false; })
                  ];
                }
                // optionalAttrs (elem event codexMatcherEvents && group ? matcher) {
                  inherit (group) matcher;
                };
              in
              nameValuePair
                "/<session-flags>/config.toml:${eventName}:${toString groupIndex}:${toString handlerIndex}"
                {
                  trusted_hash = "sha256:${builtins.hashString "sha256" (builtins.toJSON identity)}";
                }
            ) group.hooks
          ) groups
        )
      ) codexHooks
    )
  );

  codexManagedSettings = {
    inherit (config.modules.agents.code.codex) model;
    model_reasoning_effort = config.modules.agents.code.codex.modelReasoningEffort;
    approval_policy = config.modules.agents.code.codex.approvalPolicy;
    sandbox_mode = config.modules.agents.code.codex.sandboxMode;
    tui = {
      alternate_screen = "never";
      show_tooltips = false;
      theme = config.modules.agents.code.codex.theme;
    };
  }
  // optionalAttrs (codexMcpServers != { }) {
    mcp_servers = codexMcpServers;
  }
  // optionalAttrs (codexHooks != { }) {
    features.hooks = true;
    hooks = codexHooks // optionalAttrs isDarwin { state = codexHookTrust; };
  };

  codexManagedConfig =
    (pkgs.formats.toml { }).generate "codex-managed.config.toml"
      codexManagedSettings;

  # --config accepts TOML values, including nested inline tables. Render the
  # same Nix settings at build time without reading or rewriting user state.
  inlineToml =
    value:
    if builtins.isAttrs value then
      "{ ${
        concatStringsSep ", " (
          mapAttrsToList (name: item: "${builtins.toJSON name} = ${inlineToml item}") value
        )
      } }"
    else if builtins.isList value then
      "[${concatMapStringsSep ", " inlineToml value}]"
    else
      builtins.toJSON value;

  codexConfigOverrides = concatLists (
    mapAttrsToList (name: value: [
      "--config"
      "${name}=${inlineToml value}"
    ]) codexManagedSettings
  );

  codexRetrowaveTheme = pkgs.writeText "retrowave.tmTheme" ''
    <?xml version="1.0" encoding="UTF-8"?>
    <!--
    ${generatedFileWarning {
      file = ../../../config/codex/retrowave.tmTheme;
      comment = "";
    }}
    -->
    ${builtins.readFile ../../../config/codex/retrowave.tmTheme}
  '';

  codexManagedHomeFiles = {
    "${codexConfigHomeRelative}/themes/retrowave.tmTheme" = {
      force = true;
      source = codexRetrowaveTheme;
    };
  };
in
{
  options.modules.agents.code.codex = {
    enable = mkOption {
      type = types.bool;
      default = false;
    };

    package = mkOption {
      type = types.package;
      default =
        if versionAtLeast pkgs.codex.version pkgs.my.codex-bin.version then
          pkgs.codex
        else
          pkgs.my.codex-bin;
      description = "Codex CLI used for interactive sessions and the remote-control service.";
    };

    configHome = mkOption {
      type = with types; either str path;
      default = xdg.concrete.config "codex";
      description = "Codex XDG configuration directory.";
    };

    model = mkOption {
      type = types.str;
      default = "gpt-6.3-astra";
      description = "Default Codex model.";
    };

    modelReasoningEffort = mkOption {
      type = types.enum [
        "minimal"
        "low"
        "medium"
        "high"
        "xhigh"
        "max"
      ];
      default = "max";
      description = "Default Codex model reasoning effort.";
    };

    approvalPolicy = mkOption {
      type = types.enum [
        "untrusted"
        "on-request"
        "never"
      ];
      default = "never";
      description = "Default Codex command approval policy.";
    };

    sandboxMode = mkOption {
      type = types.enum [
        "read-only"
        "workspace-write"
        "danger-full-access"
      ];
      default = "danger-full-access";
      description = "Default Codex filesystem and network sandbox policy.";
    };

    theme = mkOption {
      type = types.str;
      default = "retrowave";
      description = "Codex syntax-highlighting theme.";
    };

    remoteControl.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Start the Codex managed remote-control daemon at login.";
    };
  };

  config = mkIf config.modules.agents.code.codex.enable (mkMerge [
    {
      assertions = [
        {
          assertion = hasPrefix "${toString homeManagerConfig.home.homeDirectory}/" codexConfigHome;
          message = "modules.agents.code.codex.configHome must be inside the managed user's home directory.";
        }
      ];
    }

    (platformPackages {
      inherit isDarwin;
      packages = codexPackages;
    })

    (platformEnv {
      inherit config isDarwin;
      inherit shellExports;
      envVars = codexEnvVars;
      target = "both";
    })

    (optionalAttrs (!isDarwin) {
      environment.etc."codex/config.toml".source = codexManagedConfig;

      home-manager.users.${config.user.name} = {
        home.file = codexManagedHomeFiles;

        systemd.user.services.codex-remote-control =
          mkIf config.modules.agents.code.codex.remoteControl.enable
            {
              Unit.Description = "Enable Codex remote control";

              Service = {
                Environment = [
                  "CODEX_HOME=${codexConfigHome}"
                ];
                ExecStart = "${codexCli}/bin/codex remote-control start";
                RemainAfterExit = true;
                Type = "oneshot";
              };

              Install.WantedBy = [ "default.target" ];
            };
      };
    })

    (optionalAttrs isDarwin {
      home.file = codexManagedHomeFiles;
    })
  ]);
}
