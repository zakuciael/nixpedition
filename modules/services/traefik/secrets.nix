{
  services.traefik.nixos =
    { config, lib, ... }:
    {
      options.services.traefik.cloudflare.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Use public domains and obtain TLS certificates via Cloudflare DNS.";
      };

      config = lib.mkIf config.services.traefik.cloudflare.enable {
        services.traefik.environmentFiles = [ config.sops.templates."traefik/envs".path ];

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
