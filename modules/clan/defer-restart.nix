{
  den.default.nixos =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        genAttrs
        mkIf
        mkOption
        types
        ;
      cfg = config.clan.core.deployment;
    in
    {
      options.clan.core.deployment = {
        deferRestart = mkOption {
          type = types.listOf types.str;
          default = [ ];
          example = [ "sshd" ];
          description = ''
            Systemd service names (without `.service`) that must not be
            restarted by `switch-to-configuration` during a deploy.

            Use this for services that run the deploy effect itself, or
            whose restart would abort remote activation (e.g. sshd).
            The deploy effect compares the active systems before and after
            activation. Changed units restart or reload together under the
            host lock once the effect releases it. Systemd still applies
            normal dependency and ordering rules.

            The next deployment retries pending actions for services still
            in the list, even if their definitions have not changed. A
            restart takes precedence over a reload. Each successful group
            clears its own record in /run/clan-defer-restart. A reboot
            clears both records because services start afresh.

            Multiple modules may append; duplicates are removed.
          '';
          apply = lib.unique;
        };
      };

      config = mkIf (cfg.deferRestart != [ ]) {
        environment.systemPackages = [ pkgs.clan-defer-restart ];

        systemd.tmpfiles.rules = [
          "d /run/clan-defer-restart 0755 root root -"
        ];

        systemd.services = genAttrs cfg.deferRestart (_: {
          restartIfChanged = false;
        });
      };
    };
}
