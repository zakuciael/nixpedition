{
  inputs,
  ...
}:
{
  flake-file.inputs.niks3 = {
    url = "github:Mic92/niks3";
    inputs = {
      nixpkgs.follows = "nixpkgs";
      treefmt-nix.follows = "treefmt-nix";
    };
  };

  services.niks3.nixos =
    {
      host,
      config,
      lib,
      ...
    }:
    let
      inherit (host.constants.services.niks3)
        domain
        cacheDomain
        port
        s3
        ;
    in
    {
      imports = [ inputs.niks3.nixosModules.default ];

      # Keep the binary cache up through activation; restart after deploy.
      clan.core.deployment.deferRestart = [ "niks3" ];

      virtualisation.vmVariant = {
        networking.firewall.allowedTCPPorts = [ port ];
        services.niks3.httpAddr = "0.0.0.0:${toString port}";
      };

      services.niks3 = {
        enable = true;
        httpAddr = lib.mkDefault "127.0.0.1:${toString port}";

        cacheUrl = "https://${cacheDomain}";
        serverUrl = "https://${domain}";
        readProxy.enable = false;
        nginx.enable = false;

        apiTokenFile = config.clan.core.vars.generators.niks3-api-token.files.token.path;
        signKeyFiles = [ config.clan.core.vars.generators.niks3-signing-key.files.key.path ];

        s3 = {
          inherit (s3) endpoint;
          bucket = s3.bucket_name;
          region = "auto";

          useSSL = true;

          accessKeyFile = config.clan.core.vars.generators.niks3-s3.files."access-key".path;
          secretKeyFile = config.clan.core.vars.generators.niks3-s3.files."secret-key".path;
        };

        gc = {
          enable = true;
          olderThan = "720h"; # 30 days
          # Floor is ~6h: orphan grace period uses this value, and it must
          # exceed presigned URL validity (5h) so active uploads are not aborted.
          failedUploadsOlderThan = "6h";
          # After nightly nix-gc (daily + up to 1h), not at the same midnight.
          schedule = "*-*-* 04:00:00";
          randomizedDelaySec = 1800;
        };

        oidc.providers.github = {
          issuer = "https://token.actions.githubusercontent.com";
          audience = "https://${domain}";
          rules = [
            {
              boundClaims.repository_owner = [
                "zakuciael"
                "Wittano"
              ];
              scopes = [ "write" ];
            }
            {
              # Reserve deployment pins for admins. An empty list of allowed
              # owners makes this rule impossible to satisfy with a GitHub token.
              boundClaims.repository_owner = [ ];
              scopes = [ "write" ];
              pins = [ "*.deploy.*" ];
            }
          ];
        };
      };
    };
}
