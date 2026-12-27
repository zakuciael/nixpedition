{
  lib,
  inputs,
  flake-parts-lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (flake-parts-lib) mkPerSystemOption;
in
{
  options = {
    perSystem = mkPerSystemOption {
      options.clan = {
        devShell = mkOption {
          type = types.package;
          readOnly = true;
        };
        devShellPackages = mkOption {
          type = types.listOf types.package;
          default = [ ];
        };
      };
    };
  };

  imports = [
    inputs.clan-core.flakeModules.default
  ];

  config = {
    flake-file.inputs = {
      clan-core = {
        # Nixpkgs 26.11 removed nix_2_31. Keep Clan's own input until its CLI
        # builds with the same Nixpkgs as the 26.11 hosts.
        url = "https://git.clan.lol/clan/clan-core/archive/26.05.tar.gz";
        inputs = {
          flake-parts.follows = "flake-parts";
          systems.follows = "systems";
          sops-nix.follows = "sops-nix";
        };
      };

      sops-nix = {
        url = "github:Mic92/sops-nix";
        inputs.nixpkgs.follows = "nixpkgs";
      };
    };

    flake.clan = {
      meta.name = "nixpedition";
      meta.domain = "nixpedition";
    };

    perSystem =
      {
        config,
        pkgs,
        system,
        ...
      }:
      {
        clan = {
          devShellPackages = [ inputs.clan-core.packages.${system}.clan-cli ];
          devShell = pkgs.mkShell {
            packages = config.clan.devShellPackages;
          };
        };
      };
  };
}
