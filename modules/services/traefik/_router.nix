{
  config,
  domain,
  service,
}:
if config.services.traefik.tls != null then
  {
    inherit service;
    rule = "Host(`${domain}`)";
    entryPoints = [
      "http"
      "https"
    ];
    inherit (config.services.traefik) tls;
  }
else
  {
    inherit service;
    rule = "Host(`${service}.localhost`)";
    entryPoints = [ "http" ];
  }
