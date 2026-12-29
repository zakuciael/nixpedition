{
  services.traefik.nixos =
    { config, lib, ... }:
    let
      inherit (config.services.traefik) tls;

      # Traefik reports missing entry points as errors. An empty list would
      # expose an HTTPS-only router on the default HTTP entry point.
      withoutHttps =
        name: router:
        let
          entryPoints = lib.remove "https" (router.entryPoints or [ ]);
        in
        if !(builtins.elem "https" (router.entryPoints or [ ])) then
          { ${name} = router; }
        else
          lib.optionalAttrs (entryPoints != [ ]) {
            ${name} = router // {
              inherit entryPoints;
            };
          };

      filterFile =
        _: file:
        if file ? http.routers then
          file
          // {
            http = file.http // {
              routers = file.http.routers |> lib.concatMapAttrs withoutHttps;
            };
          }
        else
          file;
    in
    {
      options.services.traefik = {
        dynamicFiles = lib.mkOption {
          internal = true;
          type = lib.types.attrsOf lib.types.json;
          apply = if tls == null then lib.mapAttrs filterFile else lib.id;
        };

        tls = lib.mkOption {
          type = lib.types.nullOr (lib.types.attrsOf lib.types.json);
          default = {
            certResolver = "cloudflare";
          };
          description = ''
            Routers inherit TLS settings from the HTTPS entry point unless they define their own tls block.
            Set certResolver to a name from staticConfigOptions.certificatesResolvers.
            Use { } for certificates loaded from files or null for HTTP only.
          '';
        };
      };

      config = lib.mkMerge [
        { virtualisation.vmVariant.services.traefik.tls = lib.mkForce null; }

        (lib.mkIf (tls != null) {
          networking.firewall = {
            allowedTCPPorts = [ 443 ];
            allowedUDPPorts = [ 443 ];
          };

          services.traefik.staticConfigOptions.entryPoints = {
            http.http.redirections.entrypoint = {
              to = "https";
              scheme = "https";
            };
            https = {
              address = ":443";
              asDefault = true;
              http = { inherit tls; };
              http3 = { };
            };
          };
        })

        (lib.mkIf ((tls.certResolver or null) == "cloudflare") {
          services.traefik = {
            environmentFiles = [ config.sops.templates."traefik/envs".path ];
            staticConfigOptions.certificatesResolvers.cloudflare.acme = {
              dnsChallenge = {
                provider = "cloudflare";
                propagation.delayBeforeChecks = 0;
              };
              email = "me@krzysztofsaczuk.pl";
              storage = "acme.json";
            };
          };

          clan.core.vars.generators = {
            "traefik-cf-token" = {
              files."token".secret = true;
              prompts.token = {
                description = "Cloudflare API token for Traefik";
                type = "hidden";
                persist = true;
              };
            };
          };

          sops.templates."traefik/envs".content = ''
            CF_DNS_API_TOKEN=${config.sops.placeholder."vars/traefik-cf-token/token"}
          '';
        })
      ];
    };
}
