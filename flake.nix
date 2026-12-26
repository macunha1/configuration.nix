# flake.nix -- Starting point for the snowball
#
# Further reading on Nix Flakes:
# Ref: https://nixos.wiki/wiki/Flakes
# Ref: https://github.com/nrdxp/nixflk#resources
#
# Implementation references:
#  + https://github.com/hlissner/dotfiles
#  + https://github.com/nrdxp/nixflk

{
  description = "Pile many flakes and you can have a beautiful snowman.";

  nixConfig = {
    extra-experimental-features = "nix-command flakes";
    flake-registry = "";
  };

  inputs = {
    # Resolve moving refs through Git so local SSH rewrites apply and CI can use HTTPS.
    # Inputs pinned by commit can use GitHub archives without a branch lookup.

    # Core dependencies.
    nixpkgs.url = "git+https://github.com/nixos/nixpkgs?ref=nixos-unstable&shallow=1";

    nixlib.url = "git+https://github.com/nix-community/nixpkgs.lib?shallow=1";

    # NixOS Hardware contain hardware-specific configurations (e.g. MacOS Wi-Fi
    # drivers, proprietary notebook battery Kernel modules, etc) that helps
    # speeding up the NixOS setup on some machines.
    #
    nixos-hardware.url = "git+https://github.com/nixos/nixos-hardware?shallow=1";
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "git+https://github.com/nix-community/home-manager?ref=master&shallow=1";
    home-manager.inputs.nixpkgs.follows = "nixlib";

    flake-parts.url = "git+https://github.com/hercules-ci/flake-parts?shallow=1";
    flake-parts.inputs.nixpkgs-lib.follows = "nixlib";

    # flake-compat = {
    #   url = "github:edolstra/flake-compat";
    #   flake = false;
    # };

    # Extras
    emacs-overlay.url = "git+https://github.com/nix-community/emacs-overlay?shallow=1";
    serena.url = "github:oraios/serena/4ae5e870e05804d7c05f296f199848061670bbcf";
    serena.inputs.nixpkgs.follows = "nixpkgs";
    doom-emacs = {
      url = "github:doomemacs/doomemacs/49213b43777c7bda1f59741aed40e55a6484d2c7";
      flake = false;
    };
    doom-emacs-modules = {
      url = "github:doomemacs/modules/e32ae6987273f5b7f4170ab844b9c9470738a13c";
      flake = false;
    };

    awesomewm-screenlock-plugin = {
      url = "git+https://github.com/macunha1/awesomewm-screenlock-plugin?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      flake-parts,
      ...
    }@inputs:

    let
      inherit (lib) attrValues;
      inherit (lib.my) mapModules mapModulesRec mapHosts;

      hostSystems = {
        nixbox = "x86_64-linux";
        nixosmos = "x86_64-linux";
        orbit = "aarch64-linux";
        macbook = "aarch64-darwin";
      };

      defaultLinuxSystem = "x86_64-linux";

      systems = lib.unique (attrValues hostSystems);

      nixpkgsConfig = { };

      # Flake package exports and standalone Home Manager receive pkgs before
      # module config exists, so keep this narrow and package-driven.
      flakePackageNixpkgsConfig = {
        allowUnfreePredicate =
          pkg:
          builtins.elem (lib.getName pkg) [
            "claude-code"
            "context-mode"
            "terraform"
            "terraform-bin"
          ];
      };

      mkConfiguredPkgs =
        system: config: extraOverlays:
        import nixpkgs {
          inherit system;
          inherit config;
          overlays = extraOverlays ++ (attrValues self.overlays);
        };

      linuxPkgs = mkConfiguredPkgs defaultLinuxSystem flakePackageNixpkgsConfig [
        inputs.emacs-overlay.overlay
      ];

      darwinPkgs = mkConfiguredPkgs hostSystems.macbook flakePackageNixpkgsConfig [
        inputs.emacs-overlay.overlay
      ];

      lib = nixpkgs.lib.extend (
        self: _super: {
          # Use nice convenient functions developed by @hlissner
          # Ref: https://github.com/hlissner/dotfiles/tree/804011f53826c226cbf7e0acd8002087a223051d/lib
          my = import ./lib {
            inherit inputs;
            pkgs = linuxPkgs;
            lib = self;
          };
        }
      );
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      inherit systems;

      perSystem =
        { system, ... }:
        let
          pkgs = mkConfiguredPkgs system flakePackageNixpkgsConfig [ inputs.emacs-overlay.overlay ];

          activate = pkgs.writeShellApplication {
            name = "activate";
            runtimeInputs = lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
              (pkgs.callPackage (inputs.home-manager + "/home-manager") { path = inputs.home-manager; })
            ];
            text = ''
              set -eu

              flake="''${FLAKE:-$PWD}"
              system_name="$(uname -s)"

              case "$system_name" in
                Darwin)
                  ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
                    # nix-installer includes nix.custom.conf; keep other daemon
                    # settings intact and own only the devenv cache fragment.
                    daemon_config=${
                      self.homeConfigurations.mcunha.config.xdg.configFile."nix/devenv-daemon.conf".source
                        or (pkgs.writeText "devenv-daemon-disabled.conf" "")
                    }
                    if ! grep -Eq '^!?include (.*/)?nix\.custom\.conf$' /etc/nix/nix.conf; then
                      echo 'Expected nix-installer to include nix.custom.conf in /etc/nix/nix.conf.' >&2
                      exit 1
                    fi
                    if ! cmp -s "$daemon_config" /etc/nix/devenv.conf \
                      || ! grep -Fxq '!include devenv.conf' /etc/nix/nix.custom.conf; then
                      sudo install -m 0644 "$daemon_config" /etc/nix/devenv.conf
                      if ! grep -Fxq '!include devenv.conf' /etc/nix/nix.custom.conf; then
                        printf '\n!include devenv.conf\n' | sudo tee -a /etc/nix/nix.custom.conf > /dev/null
                      fi
                      sudo launchctl kickstart -k system/org.nixos.nix-daemon
                    fi
                  ''}
                  home_config="''${HOME_CONFIG:-''${CONFIG_USER:-''${USER:-mcunha}}}"
                  exec home-manager switch --flake "$flake#$home_config" --impure
                  ;;
                Linux)
                  nixos_host="''${NIXOS_HOST:-''${HOST:-$(hostname)}}"
                    exec nixos-rebuild --flake "$flake#$nixos_host" --impure switch
                  ;;
                *)
                  printf 'Unsupported OS: %s\n' "$system_name" >&2
                  exit 1
                  ;;
              esac
            '';
          };
        in
        {
          apps.activate = {
            type = "app";
            program = "${activate}/bin/activate";
            meta.description = "Activate the local NixOS or standalone Home Manager configuration";
          };
          packages = builtins.removeAttrs (mapModules ./packages (
            p: (pkgs.newScope { inherit inputs; }) p { }
          )) (lib.optionals (!pkgs.stdenv.hostPlatform.isDarwin) [ "emacs-plus-darwin" ]);

          checks.configuration-evaluation = pkgs.writeText "configuration-evaluation" (
            lib.concatStringsSep "\n" (
              lib.mapAttrsToList (
                name: host:
                "${name}: ${builtins.unsafeDiscardStringContext host.config.system.build.toplevel.drvPath}"
              ) self.nixosConfigurations
              ++ [
                "mcunha: ${builtins.unsafeDiscardStringContext self.homeConfigurations.mcunha.activationPackage.drvPath}"
              ]
            )
            + "\n"
          );
          checks.serena-modules =
            let
              results = import ./packages/serena/tests/module-integration.nix { flake = self; };
              passed =
                value: if builtins.isAttrs value then lib.all passed (builtins.attrValues value) else value == true;
            in
            assert lib.assertMsg (passed results)
              "Code-intelligence ownership or server selection checks failed";
            pkgs.writeText "code-intelligence-checks.json" (builtins.toJSON results);
          checks.serena = pkgs.my.serena.tests.managed-servers;
          checks.development-runtimes = import ./tests/development-runtimes.nix {
            inherit lib pkgs;
            config =
              if pkgs.stdenv.hostPlatform.isDarwin then
                self.homeConfigurations.mcunha.config
              else if system == hostSystems.orbit then
                self.nixosConfigurations.orbit.config
              else
                self.nixosConfigurations.nixbox.config;
          };
          devShells.default = import ./shell.nix { inherit pkgs; };
        };

      flake = {
        lib = lib.my;

        overlays = {
          default = _final: prev: {
            my = self.packages.${prev.stdenv.hostPlatform.system or defaultLinuxSystem};
          };
        }
        // mapModules ./overlays import;

        nixosModules = {
          dotfiles = import ./.;
        }
        // mapModulesRec ./modules import;

        nixosConfigurations = mapHosts ./hosts {
          system = defaultLinuxSystem;
          ignoredHosts = [ "macbook" ];
          hostSystemOverrides = builtins.removeAttrs hostSystems [ "macbook" ];
          inherit nixpkgsConfig;
          nixpkgsOverlays = [ inputs.emacs-overlay.overlay ] ++ attrValues self.overlays;
        };

        ## macOS standalone home-manager configurations
        #
        # # First-time setup:
        # nix run nixpkgs#home-manager -- switch --flake .#mcunha --impure
        #
        # # Subsequent runs:
        # home-manager switch --flake .#mcunha --impure
        homeConfigurations."mcunha" = home-manager.lib.homeManagerConfiguration {
          pkgs = darwinPkgs;
          modules = [ ./hosts/macbook ];
          extraSpecialArgs = {
            inherit inputs;
            isDarwin = true;
          };
        };
      };
    };
}
