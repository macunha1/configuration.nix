# networking/terraform.nix -- https://www.terraform.io/
#
# From the Chaos that is a Cloud Systems' Engineering life, Terraform is the
# only constant across configurations and providers.
#
# No matter if you're running a Data Lake, Serverless Web app or embedded
# system. On top of that at this point in time it doesn't even matter if you're
# using cloud, as you might as well order a Domino's pizza using Terraform.
# Ref: https://github.com/ndmckinley/terraform-provider-dominos
#
# This module owns one stable Terraform version across configured machines.
# Add project-scoped multi-version support only when a real compatibility need
# justifies the extra state and maintenance boundary.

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
  # Some standalone evaluations pass plain nixpkgs.lib, so lib.my may be absent.
  # Import the generator directly in that case.
  inherit (lib.my or (import ../../lib/generators.nix { inherit lib pkgs; }))
    generatedFileWarning
    shellExports
    ;

  inherit (lib.my or (import ../../lib/modules/utils.nix { inherit lib; }))
    platformEnv
    platformPackages
    ;

  xdg = (lib.my or (import ../../lib/paths.nix { inherit lib; })).xdgPaths {
    inherit config isDarwin;
  };

  terraformEnvVars = {
    TF_CLI_CONFIG_FILE = xdg.concrete.config "terraform/rc.hcl";
    TF_PLUGIN_CACHE_DIR = xdg.concrete.cache "terraform/plugins";
  };

  # Terraform rc.hcl - same content on both platforms.
  # Disables telemetry and sets a shared plugin cache to avoid re-downloading.
  terraformRcText = ''
    ${generatedFileWarning { file = ./terraform.nix; }}

    disable_checkpoint           = true
    disable_checkpoint_signature = true
  '';

  # ZSH plugin - fetched by Nix so it is pinned and reproducible.
  # The plugin extends OMZ's terraform support but has no OMZ dependency,
  # so it survives the planned OMZ removal.
  zshPlugin = pkgs.fetchFromGitHub {
    owner = "macunha1";
    repo = "zsh-terraform";
    rev = "765393233a42ea4d854059a40b6ef6961132fd78";
    hash = "sha256-00fLxHX0WadJ1RXBfp8CVc377kxFmB2bZZjmRHuOZLQ=";
  };

  terraformBin = config.modules.networking.terraform.package;

  # Implement a Terraform wrapper, with a pass-backed secret store for the API
  # tokens. Tokens are expected to be inside `tokens/terraform/<TF_URL>` e.g.:
  # `tokens/terraform/app.terraform.io` for HashiCorp Terraform Cloud.
  #
  # Which is implemented to [1] enhance security on the API token, and
  # [2] support XDG config dirs (i.e.: workaround enforced ~/.terraform.d/ for
  # the credentials), allowing to set TF_CLI_CONFIG_FILE and keep that
  # unambiguous.
  terraformWrapper = pkgs.writeScriptBin "terraform" ''
    #!${pkgs.stdenv.shell}
    ${generatedFileWarning { file = ./terraform.nix; }}
    set -e

    # Load pass-backed Terraform tokens into TF_TOKEN_* variables.
    load_terraform_tokens() {
      local token_root secret token_secret_path env_name token

      token_root="${xdg.shell.config "pass/tokens/terraform"}"
      [[ -n "''${PASSWORD_STORE_DIR:-}" ]] && \
        token_root="''${PASSWORD_STORE_DIR}/tokens/terraform"
      [[ -d "''${token_root}" ]] || return 0

      while IFS= read -r secret; do
        token_secret_path="''${secret#"$token_root"/}"
        token_secret_path="''${token_secret_path%.gpg}"

        env_name="$(printf '%s\n' "''${token_secret_path}" | \
          awk '{ gsub(/[.\/-]/, "_"); print "TF_TOKEN_" $0 }')"
        token="$(pass show "tokens/terraform/''${token_secret_path}")"
        export "''${env_name}=''${token}"
      done < <(find "''${token_root}" -type f -name '*.gpg' | sort)
    }

    terraform_subcommand() {
      local arg

      for arg in "$@"; do
        case "''${arg}" in
          -chdir=*)
            ;;
          -help|--help|-version|--version)
            return 1
            ;;
          -*)
            ;;
          *)
            printf '%s\n' "''${arg}"
            return 0
            ;;
        esac
      done

      return 1
    }

    terraform_is_help_or_version() {
      local arg

      for arg in "$@"; do
        case "''${arg}" in
          -help|--help|-version|--version)
            return 0
            ;;
        esac
      done

      return 1
    }

    terraform_command_loads_tokens() {
      local command

      [[ "''${TERRAFORM_WRAPPER_LOAD_TOKENS:-}" == "1" ]] && return 0
      [[ "''${TERRAFORM_WRAPPER_SKIP_TOKENS:-}" == "1" ]] && return 1
      terraform_is_help_or_version "$@" && return 1

      command="$(terraform_subcommand "$@")" || return 1

      case "''${command}" in
        apply|console|destroy|force-unlock|get|import|init|login|logout|output|plan|providers|refresh|state|taint|test|untaint|workspace)
          return 0
          ;;
      esac

      return 1
    }

    ${pkgs.coreutils}/bin/install -d -m 0700 -- "$TF_PLUGIN_CACHE_DIR"
    terraform_command_loads_tokens "$@" && load_terraform_tokens
    exec ${terraformBin}/bin/terraform "$@"
  '';

  terraformPackage =
    if config.modules.networking.terraform.wrapper.enable then terraformWrapper else terraformBin;
in
{
  options.modules.networking.terraform = {
    package = mkOption {
      type = types.package;
      default =
        if lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.my.terraform-bin then
          pkgs.my.terraform-bin
        else
          pkgs.terraform;
      description = "Terraform CLI used by the wrapper, the unwrapped installation, and terraform-ls.";
    };

    languageServer = mkLanguageServerOptions {
      config = config.modules.networking.terraform.languageServer;
      package = pkgs.terraform-ls;
      arguments = [ "serve" ];
      runtimePackages = [ terraformBin ];
      languageId = "terraform";
    };
    enable = mkOption {
      type = types.bool;
      default = false;
    };

    # Whether or not to enable the Terraform Wrapper that supports the
    # pass-backed secret store for API tokens, this is a requirement to support
    # XDG config dirs (i.e. avoid ~/.terraform.d completely)
    wrapper.enable = mkOption {
      type = types.bool;
      default = true;
    };
  };

  config = mkIf config.modules.networking.terraform.enable (mkMerge [
    (mkIf config.modules.networking.terraform.languageServer.enable (mkLanguageServerContribution {
      inherit isDarwin;
      name = "terraform";
      server = config.modules.networking.terraform.languageServer;
    }))

    # Source the zsh plugin on both platforms when zsh is active.
    # Sourced from the Nix store.
    (mkIf config.modules.shell.zsh.enable {
      modules.shell.zsh.init = ''
        source "${zshPlugin}/terraform.plugin.zsh"
      '';
    })

    (platformPackages {
      inherit isDarwin;
      packages = [ terraformPackage ];
    })

    (platformEnv {
      inherit config isDarwin;
      inherit shellExports;
      envVars = terraformEnvVars;
      target = "both";
    })

    (optionalAttrs (!isDarwin) {
      home.configFile."terraform/rc.hcl".text = terraformRcText;
    })

    (optionalAttrs isDarwin {
      xdg.configFile."terraform/rc.hcl".text = terraformRcText;
    })
  ]);
}
