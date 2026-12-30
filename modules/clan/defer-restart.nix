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
        filterAttrs
        hasSuffix
        mapAttrs'
        mkIf
        mkOption
        nameValuePair
        removeSuffix
        splitString
        types
        ;
      cfg = config.clan.core.deployment;
      inherit (config.systemd) services sockets targets;

      # Targets and sockets can carry a stop between services. Only services
      # have restartIfChanged and can be passed to clan-defer-restart.
      withSuffix = suffix: mapAttrs' (name: unit: nameValuePair "${name}.${suffix}" unit);
      units = withSuffix "service" services // withSuffix "socket" sockets // withSuffix "target" targets;
      node = key: { inherit key; };
      dependencies =
        { key }:
        let
          # NixOS merges requires, bindsTo and partOf with direct unitConfig
          # declarations. Each directive can contain several unit names.
          settings = units.${key}.unitConfig;
          names = directive: splitString " " (toString (settings.${directive} or [ ]));
          # requiredBy creates a .requires symlink in the opposite direction.
          requiredByLinks =
            units |> filterAttrs (_: other: builtins.elem key other.requiredBy) |> builtins.attrNames;
        in
        (names "Requires" ++ names "BindsTo" ++ names "PartOf" ++ requiredByLinks)
        |> builtins.filter (name: units.${name}.enable or false)
        |> map node;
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
            List only the services to keep running. NixOS services required
            through Requires, BindsTo or PartOf are included transitively.
            Wants and ordering dependencies do not propagate stops.
            The deploy effect compares the active systems before and after
            activation. Changed units restart or reload together under the
            host lock once the effect releases it. Systemd still applies
            normal dependency and ordering rules.

            The next deployment retries pending actions for services still
            in the resolved list, even if their definitions have not changed. A
            restart takes precedence over a reload. Each successful group
            clears its own record in /run/clan-defer-restart. A reboot
            clears both records because services start afresh.

            Multiple modules may append; duplicates are removed.
          '';
          apply = lib.unique;
        };

        deferredServices = mkOption {
          type = types.listOf types.str;
          readOnly = true;
          description = "Services protected during activation and checked by the deploy effect.";
          default =
            builtins.genericClosure {
              startSet = map (name: node "${name}.service") cfg.deferRestart;
              operator = dependencies;
            }
            |> builtins.filter (entry: hasSuffix ".service" entry.key)
            |> map (entry: removeSuffix ".service" entry.key);
        };
      };

      # Set the flag inside each service. Generating service names from the
      # resolved list would require that list to evaluate its own inputs.
      options.systemd.services = mkOption {
        type = types.attrsOf (
          types.submodule (
            { name, ... }: {
              config.restartIfChanged = mkIf (builtins.elem name cfg.deferredServices) false;
            }
          )
        );
      };

      config = mkIf (cfg.deferRestart != [ ]) {
        environment.systemPackages = [ pkgs.clan-defer-restart ];

        systemd.tmpfiles.rules = [
          "d /run/clan-defer-restart 0755 root root -"
        ];
      };
    };
}
