{
  services.traefik.nixos =
    { config, lib, ... }:
    {
      options.services.traefik.tls = lib.mkOption {
        type = lib.types.nullOr (lib.types.attrsOf lib.types.json);
        default = {
          certResolver = "cloudflare";
        };
        description = ''
          TLS settings for the HTTPS entry point and service routers.
          Set certResolver to a name from staticConfigOptions.certificatesResolvers.
          Use { } for certificates loaded from files or null for HTTP only.
        '';
      };

      config = lib.mkIf ((config.services.traefik.tls.certResolver or null) == "cloudflare") {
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
      };
    };
}
