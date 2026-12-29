{
  lib,
  inputs,
  flake-parts-lib,
  ...
}:
let
  inherit (lib)
    mapAttrs
    mkForce
    mkOption
    types
    ;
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

    flake.clan =
      { config, ... }:
      {
        meta = {
          name = "nixpedition";
          domain = "nixpedition";
        };

        # Clan forces nixpkgs.pkgs for generators, which conflicts with per-host
        # nixpkgs.config. Set only the platform until Clan stops overriding pkgs.
        clanInternals.machines =
          config.clanInternals.systems
          |> mapAttrs (
            system: _:
            config.nixosConfigurations
            |> mapAttrs (
              _: machine:
              machine.extendModules {
                modules = [ { nixpkgs.hostPlatform = mkForce system; } ];
              }
            )
          )
          |> mkForce;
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
