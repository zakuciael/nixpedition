{
  services.nixbot.terranix =
    { host, ... }:
    {
      global =
        { lib, utils, ... }:
        let
          inherit (host.constants.services.nixbot) domain;
          zone_id = utils.mkCfZoneIdRefBySubdomain domain;
        in
        {
          resource = {
            cloudflare_dns_record.nixbot = {
              inherit zone_id;
              name = domain;
              type = "A";
              proxied = true;
              ttl = 1; # set to `1` when `proxied = true`
              comment = "nixbot";
              content = lib.tf.ref "local.machine-${host.hostName}-ipv4";
            };

            # Browser Integrity Check can reject API clients such as
            # nixbot-id-token before NixBot can authenticate the request.
            cloudflare_ruleset."nixbot-api" = {
              inherit zone_id;
              name = "NixBot API configuration";
              kind = "zone";
              phase = "http_config_settings";
              rules = [
                {
                  ref = "nixbot-api";
                  description = "Disable Browser Integrity Check for the NixBot API";
                  expression = ''(http.host eq "${domain}" and starts_with(http.request.uri.path, "/api/"))'';
                  action = "set_config";
                  action_parameters.bic = false;
                }
              ];
            };
          };
        };
    };
}
