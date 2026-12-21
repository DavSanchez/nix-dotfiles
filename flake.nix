{
  description = "DavSanchez's Nix configs";

  inputs = {
    # Nixpkgs
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";

    # You can access packages and modules from different nixpkgs revs
    # at the same time. Here's a working example:
    nixpkgs-stable.url = "github:nixos/nixpkgs/nixos-26.11";
    # Also see the 'stable-packages' overlay at 'overlays/default.nix'.

    # Home manager
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    # nix-darwin
    darwin.url = "github:LnL7/nix-darwin";
    darwin.inputs.nixpkgs.follows = "nixpkgs";

    hardware.url = "github:nixos/nixos-hardware";
    hardware.inputs.nixpkgs.follows = "nixpkgs";

    nix-relic.url = "github:DavSanchez/Nix-Relic";
    nix-relic.inputs.nixpkgs.follows = "nixpkgs";

    # Editors
    ## NixVim
    # nixvim.url = "github:nix-community/nixvim";
    # nixvim.inputs.nixpkgs.follows = "nixpkgs";
    # nix-doom-emacs.url = "github:nix-community/nix-doom-emacs";

    # Uniform colors across all apps
    catppuccin.url = "github:catppuccin/nix";
    catppuccin.inputs.nixpkgs.follows = "nixpkgs";

    # Deployment
    deploy-rs.url = "github:serokell/deploy-rs";
    deploy-rs.inputs.nixpkgs.follows = "nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    # Hermes Agent
    ## Pinned to a stable release tag (upstream's default channel for source
    ## installs since 2026-10). Dependabot updates it; the obsolete date-tag
    ## scheme is filtered and downgrade proposals do not auto-merge. Manual
    ## fallback: change the tag and run `nix flake update hermes-agent`.
    hermes-agent.url = "github:NousResearch/hermes-agent/v1.0.6";

    # Agent CLIs that nixpkgs does not carry.
    ## Autolith pins its own nixpkgs in lockstep with the SBCL version and the
    ## Quicklisp package set generated against it, so that input is not followed.
    ## Tracks upstream's default branch, which is its documented Nix install
    ## channel (`nix run github:lambda-symbolics/autolith`); it cuts releases
    ## hourly, so a tag pin is stale before CI finishes. Dependabot updates it
    ## (manual fallback: `nix flake update autolith`).
    autolith.url = "github:lambda-symbolics/autolith";

    # Multi-language formatter (`nix fmt`), configured in treefmt.nix.
    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      darwin,
      deploy-rs,
      treefmt-nix,
      ...
    }@inputs:
    let
      # Supported systems for flake packages, shell, etc.
      systems = [
        "aarch64-linux"
        "x86_64-linux"
        "aarch64-darwin"
      ];
      # This is a function that generates an attribute by calling a function you
      # pass to it, with each system as an argument
      forAllSystems = nixpkgs.lib.genAttrs systems;

      # Turns a Raspberry Pi nixosConfiguration into a custom, bootable SD image for
      # its board — see lib/nixos-sd-image.nix.
      sdImageFor = import ./lib/nixos-sd-image.nix { inherit nixpkgs; };

      # Every tool the Justfile recipes, `scripts/` and CI workflows shell out
      # to. Exposed as the default devShell (so `nix develop` puts them on PATH)
      # and built by a `checks` entry, so a nixpkgs bump that breaks any of them
      # fails CI instead of a recipe or workflow at runtime.
      scriptTools =
        pkgs: with pkgs; [
          bashInteractive
          coreutils
          findutils
          gnugrep
          just
          jq
          sops
          ssh-to-age
          openssh
          zstd
          e2fsprogs
          netcat
          dix
          nix-diff
          shellcheck
        ];

      # treefmt-nix configuration (treefmt.nix) driving `nix fmt` and the
      # `formatting` flake check.
      treefmtEval = forAllSystems (
        system: treefmt-nix.lib.evalModule nixpkgs.legacyPackages.${system} ./treefmt.nix
      );
    in
    {
      # Custom packages
      # Acessible through 'nix build', 'nix shell', etc
      packages =
        nixpkgs.lib.recursiveUpdate
          (forAllSystems (
            system:
            let
              pkgs = nixpkgs.legacyPackages.${system};
              allPkgs = import ./pkgs { inherit pkgs; };
            in
            nixpkgs.lib.filterAttrs (
              _: pkg: !(pkg ? meta.platforms) || nixpkgs.lib.elem system pkg.meta.platforms
            ) allPkgs
          ))
          {
            # Custom per-host SD images (`just sd-image <host>`) — see lib/nixos-sd-image.nix.
            aarch64-linux = {
              mora-sd-image = (sdImageFor self.nixosConfigurations.mora).config.system.build.sdImage;
              bruma-sd-image = (sdImageFor self.nixosConfigurations.bruma).config.system.build.sdImage;
              duende-sd-image = (sdImageFor self.nixosConfigurations.duende).config.system.build.sdImage;
            };
          };

      # `nix develop` shell with every tool the Justfile, `scripts/` and CI use.
      # `mkShellNoCC` keeps the closure (and the `dev-shell` check below) lean:
      # these recipes run tools, they don't compile anything.
      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShellNoCC { packages = scriptTools pkgs; };
        }
      );

      # Formatter for all repository sources, available through 'nix fmt'
      formatter = forAllSystems (system: treefmtEval.${system}.config.build.wrapper);
      # Your custom packages and modifications, exported as overlays
      overlays = import ./overlays { inherit inputs; };
      # Reusable nixos modules you might want to export
      # These are usually stuff you would upstream into nixpkgs
      nixosModules = import ./modules/nixos;
      # Reusable nix-darwin modules you might want to export
      # These are usually stuff you would upstream into nix-darwin
      darwinModules = import ./modules/darwin;
      # Reusable Home Manager modules you might want to export
      # These are usually stuff you would upstream into home-manager
      homeModules = import ./modules/home;

      # templates = import ./templates;

      nixosConfigurations = {
        # Raspberry Pi boards: `nixos-hardware` board profile (kernel + config.txt) plus
        # hosts/nixos/modules/raspberry-pi.nix, which matches the official SD image's layout.
        mora = nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/nixos/mora.nix ];
        };
        bruma = nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/nixos/bruma.nix ];
        };
        duende = nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/nixos/duende.nix ];
        };
        eter = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/nixos/eter.nix ];
        };
      };
      # macOS systems using nix-darwin
      darwinConfigurations = {
        sierpe = darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/darwin/sierpe.nix ];
        };
        solio = darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/darwin/solio.nix ];
        };
        V9X576T260 = darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/darwin/nr.nix ];
        };
        linux-builder-bootstrap = darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/darwin/ci/linux-builder-bootstrap.nix ];
        };
      };

      homeConfigurations = {
        "david@sierpe" = home-manager.lib.homeManagerConfiguration {
          pkgs = nixpkgs.legacyPackages.aarch64-darwin; # Home-manager requires 'pkgs' instance
          extraSpecialArgs = {
            inherit inputs;
          };
          modules = [ ./home/darwin/sierpe.nix ];
        };
        "david@solio" = home-manager.lib.homeManagerConfiguration {
          pkgs = nixpkgs.legacyPackages.aarch64-darwin;
          extraSpecialArgs = {
            inherit inputs;
          };
          modules = [ ./home/darwin/solio.nix ];
        };
        "davidsanchez@V9X576T260" = home-manager.lib.homeManagerConfiguration {
          pkgs = nixpkgs.legacyPackages.aarch64-darwin;
          extraSpecialArgs = {
            inherit inputs;
          };
          modules = [ ./home/darwin/home-nr.nix ];
        };
      };

      # Forward the local SSH agent so `sudo` on the target can authenticate the
      # activation commands with a key (`security.pam.sshAgentAuth`, see
      # hosts/nixos/modules/deploy.nix) instead of a password or NOPASSWD.
      # These options are also passed to `nix copy` as NIX_SSHOPTS.
      deploy.sshOpts = [ "-A" ];

      # Targets are addressed by Tailscale MagicDNS name, so `deploy .#<host>`
      # works from anywhere the tailnet is up (not just the home LAN). On first
      # boot, before a host has joined the tailnet, use
      # `deploy --hostname <host>.local .#<host>` (or `--hostname <ip>`).
      deploy.nodes = {
        eter = {
          hostname = "eter";
          sshUser = "david";
          profiles.system = {
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.eter;
          };
        };
        mora = {
          hostname = "mora";
          sshUser = "david";
          profiles.system = {
            user = "root";
            path = deploy-rs.lib.aarch64-linux.activate.nixos self.nixosConfigurations.mora;
          };
        };
        bruma = {
          hostname = "bruma";
          sshUser = "david";
          profiles.system = {
            user = "root";
            path = deploy-rs.lib.aarch64-linux.activate.nixos self.nixosConfigurations.bruma;
          };
        };
        # duende is currently disabled.
        # duende = {
        #   hostname = "duende";
        #   sshUser = "david";
        #   profiles.system = {
        #     user = "root";
        #     path = deploy-rs.lib.aarch64-linux.activate.nixos self.nixosConfigurations.duende;
        #   };
        # };
      };

      checks =
        let
          deployChecks = nixpkgs.lib.genAttrs systems (
            system: deploy-rs.lib.${system}.deployChecks self.deploy
          );
          # One `deploy-activate-<node>` per node, exposed only under the node's own
          # system. The aggregate `deploy-activate` above spans every node, so
          # building it needs both Linux architectures (fine from a Mac with the
          # linux-builder). CI instead runs each runner's own nodes, so no runner
          # compiles the other architecture's kernel under emulation.
          nodeActivateChecks =
            system:
            nixpkgs.lib.concatMapAttrs (
              name: node:
              nixpkgs.lib.optionalAttrs
                (self.nixosConfigurations.${name}.pkgs.stdenv.hostPlatform.system == system)
                {
                  "deploy-activate-${name}" =
                    (deploy-rs.lib.${system}.deployChecks (self.deploy // { nodes.${name} = node; })).deploy-activate;
                }
            ) self.deploy.nodes;
          darwinTestSuite =
            let
              darwinTests = import ./lib/darwin-tests.nix {
                inherit (nixpkgs) lib;
                inherit darwin;
              };
            in
            darwinTests.makeTestSuite {
              system = "aarch64-darwin";
              modules = [
                self.darwinModules.networking
                self.darwinModules.stevenblack
              ];
              dir = ./tests/darwin;
            };
          perSystem = nixpkgs.lib.genAttrs systems (
            system:
            (deployChecks.${system} or { })
            // nodeActivateChecks system
            // {
              # Building the devShell realises every package in `scriptTools`, so
              # a nixpkgs revision that breaks one fails here rather than in a
              # recipe.
              dev-shell = self.devShells.${system}.default;
              # Verify every source treefmt knows about is formatted.
              formatting = treefmtEval.${system}.config.build.check self;
            }
          );
        in
        perSystem
        // {
          aarch64-darwin = perSystem.aarch64-darwin // darwinTestSuite;
        };
    };
}
