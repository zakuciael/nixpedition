{
  services.nixbot.traefik =
    {
      host,
      config,
      lib,
      ...
    }:
    let
      inherit (config.services.traefik) tls;
      inherit (host.constants.services.nixbot) domain port;
    in
    {
      nixbot.http = {
        routers.nixbot = {
          rule = if tls == null then "Host(`nixbot.localhost`)" else "Host(`${domain}`)";
          entryPoints = [ "http" ] ++ lib.optional (tls != null) "https";
          service = "nixbot";
        }
        // lib.optionalAttrs (tls != null) { inherit tls; };

        serversTransports.nixbot = {
          # respondingTimeouts = {
          #   readTimeout = "3600s";
          #   writeTimeout = "0";
          #   idleTimeout = "180s";
          # };
          forwardingTimeouts = {
            dialTimeout = "120s"; # ~ proxy_connect_timeout
            responseHeaderTimeout = "3600s"; # ~ proxy_read_timeout (time to first response byte)
            idleConnTimeout = "90s";
          };
        };

        services.nixbot = {
          loadBalancer = {
            serversTransport = "nixbot";
            passHostHeader = true;
            servers = [
              {
                url = "http://localhost:${toString port}";
              }
            ];
          };
        };
      };
    };
}
