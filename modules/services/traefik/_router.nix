{
  config,
  domain,
  service,
}:
if config.services.traefik.cloudflare.enable then
  {
    inherit service;
    rule = "Host(`${domain}`)";
    entryPoints = [
      "http"
      "https"
    ];
    tls.certResolver = "cloudflare";
  }
else
  {
    inherit service;
    rule = "Host(`${service}.localhost`)";
    entryPoints = [ "http" ];
  }
