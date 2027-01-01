{
  lib,
  den,
  # deadnix: skip
  __findFile ? __findFile,
  ...
}:
let
  inherit (lib)
    mkDefault
    getExe
    optionalAttrs
    versionAtLeast
    getVersion
    ;
in
{
  den = {
    schema = {
      host.includes = [
        <den/mutual-provider>
        <den/define-user>
        <virtualisation/nixos-containers>
        den.batteries.inputs'
        den.batteries.self'
      ];

      # Enable Home-Manager as default for all users, unless they specify other classes.
      user.classes = mkDefault [ "homeManager" ];
    };

    default = {
      nixos =
        {
          pkgs,
          config,
          lib,
          ...
        }:
        {
          system.stateVersion = "26.11";
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
          };

          clan.core = {
            enableRecommendedDefaults = true;
            # Both hosts set system.stateVersion above.
            settings.state-version.enable = false;
          };

          boot.loader = {
            timeout = mkDefault 1;
            grub = {
              efiSupport = true;
              efiInstallAsRemovable = true;
              device = "nodev";
              # Cap system profile generations so rollbacks do not pin the store.
              configurationLimit = 5;
            };
          };

          networking = {
            # Explicitly ensure that the Firewall is enabled.
            firewall.enable = true;

            # Set `nftables` as the default Firewall backend.
            nftables.enable = true;
          };

          environment = {
            enableAllTerminfo = true;
            systemPackages = lib.mkBefore [
              # Prefer the full Git tools over Clan’s gitMinimal.
              (lib.hiPrio pkgs.git)
              pkgs.neovim
              pkgs.pciutils

              # enableAllTerminfo includes two rxvt variants with identical terminfo files.
              # buildEnv uses the first priority it sees for each output. Remove this
              # override once both hosts build without it and report no rxvt collisions.
              # See https://github.com/NixOS/nixpkgs/pull/60365 for the warning behavior.
              (lib.hiPrio pkgs.rxvt-unicode-unwrapped.terminfo)
            ];
          };

          nix = {
            settings = {
              auto-optimise-store = true;
              experimental-features = [ "pipe-operators" ];
              trusted-users = [ "@wheel" ];

              download-buffer-size = 268435456; # 256 MiB
              http-connections = 50;

              min-free = 15 * 1024 * 1024 * 1024; # 15 GiB
              max-free = 40 * 1024 * 1024 * 1024; # 40 GiB
            }
            // optionalAttrs (versionAtLeast (getVersion config.nix.package) "2.35") {
              # Nix 2.35+: prefer HTTP/3 for substituters; ignored/absent on older nix.
              http3 = true;
            };

            gc = {
              automatic = true;
              dates = "daily";
              randomizedDelaySec = "1h";
              options = "--delete-older-than 7d";
            };
          };

          time.timeZone = "Europe/Warsaw";
          services.xserver.xkb.layout = "pl";
          console.useXkbConfig = true;
          i18n = {
            defaultLocale = "en_US.UTF-8";
            extraLocaleSettings = {
              LC_ADDRESS = "pl_PL.UTF-8";
              LC_IDENTIFICATION = "pl_PL.UTF-8";
              LC_MEASUREMENT = "pl_PL.UTF-8";
              LC_MONETARY = "pl_PL.UTF-8";
              LC_NAME = "pl_PL.UTF-8";
              LC_NUMERIC = "pl_PL.UTF-8";
              LC_PAPER = "pl_PL.UTF-8";
              LC_TELEPHONE = "pl_PL.UTF-8";
              LC_TIME = "pl_PL.UTF-8";
            };
          };

          # Defaults for services that might or might not be enabled
          services.postgresql.package = pkgs.postgresql_18_jit;
        };

      homeManager =
        { pkgs, ... }:
        {
          home = {
            shellAliases."vim" = "${getExe pkgs.neovim}";
            stateVersion = "26.11";
          };
        };
    };
  };
}
