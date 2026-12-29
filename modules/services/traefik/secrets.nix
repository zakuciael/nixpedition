{
  services.traefik.nixos =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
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

      virtualisation.vmVariant.clan.core.vars.generators.traefik-cf-token = {
        prompts = lib.mkForce { };
        runtimeInputs = [ pkgs.openssl ];
        script = lib.mkForce ''
          openssl rand -hex 20 | tr -d '\n' > "$out/token"
        '';
      };

      sops.templates."traefik/envs".content = ''
        CF_DNS_API_TOKEN=${config.sops.placeholder."vars/traefik-cf-token/token"}
      '';
    };
}
