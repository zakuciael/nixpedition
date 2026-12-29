{
  services.niks3.traefik =
    {
      host,
      config,
      lib,
      ...
    }:
    let
      inherit (config.services.traefik) tls;
      inherit (host.constants.services.niks3) domain;
      cfg = config.services.niks3;
    in
    {
      binary-cache.http = {
        routers.binary-cache = {
          rule = if tls == null then "Host(`binary-cache.localhost`)" else "Host(`${domain}`)";
          entryPoints = [ "http" ] ++ lib.optional (tls != null) "https";
          service = "binary-cache";
        }
        // lib.optionalAttrs (tls != null) { inherit tls; };

        serversTransports.binary-cache.forwardingTimeouts = {
          dialTimeout = cfg.nginx.proxyTimeout;
          responseHeaderTimeout = cfg.nginx.proxyTimeout;
        };

        services.binary-cache = {
          loadBalancer = {
            serversTransport = "binary-cache";
            passHostHeader = true;
            servers = [
              {
                url = "http://${cfg.httpAddr}";
              }
            ];
          };
        };
      };
    };
}
