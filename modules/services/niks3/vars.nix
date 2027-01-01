{
  services.niks3.nixos =
    {
      host,
      config,
      pkgs,
      ...
    }:
    let
      cfg = config.services.niks3;
    in
    {
      clan.core.vars.generators = {
        niks3-constants = {
          files = {
            port.secret = false;
            domain.secret = false;
            cacheDomain.secret = false;
            "github.repositoryOwners".secret = false;
            "nixbot.issuer".secret = false;
            "nixbot.pinRepositories".secret = false;
            "s3.bucket_name".secret = false;
            "s3.endpoint".secret = false;
          };

          prompts = {
            port = {
              description = "Port for the niks3 server";
              persist = true;
              type = "line";
            };
            domain = {
              description = "Write/API domain for the niks3 server (e.g. niks3.example.com)";
              persist = true;
              type = "line";
            };
            cacheDomain = {
              description = "Public binary-cache read domain (e.g. cache.example.com)";
              persist = true;
              type = "line";
            };
            "github.repositoryOwners" = {
              description = "Repo owners allowed to upload via GitHub Actions (owner, owner)";
              persist = true;
              type = "line";
            };
            "nixbot.issuer" = {
              description = "NixBot OIDC issuer URL";
              persist = true;
              type = "line";
            };
            "nixbot.pinRepositories" = {
              description = "GitHub repos allowed to pin deployments (owner/repo, owner/repo)";
              persist = true;
              type = "line";
            };
            "s3.bucket_name" = {
              description = "S3 Bucket name for the niks3 server";
              persist = true;
              type = "line";
            };
            "s3.endpoint" = {
              description = "S3 Endpoint for the niks3 server";
              persist = true;
              type = "line";
            };
          };
        };

        niks3-api-token = {
          files."token" = {
            secret = true;
            owner = cfg.user;
            inherit (cfg) group;
          };

          script = /* bash */ ''
            openssl rand -base64 32 > $out/token
          '';

          runtimeInputs = [
            pkgs.openssl
          ];
        };
        niks3-signing-key = {
          files = {
            "key" = {
              secret = true;
              owner = cfg.user;
              inherit (cfg) group;
            };
            "key.pub".secret = false;
          };

          # Key name must stay cacheDomain-1 (e.g. cache.zakku.eu-1). Do not
          # force-regenerate existing key material when updating this script.
          script = /* bash */ ''
            nix --extra-experimental-features "nix-command flakes" \
              key generate-secret --key-name "${host.constants.services.niks3.cacheDomain}-1" > $out/key
            nix --extra-experimental-features "nix-command flakes" \
              key convert-secret-to-public < $out/key > $out/key.pub
          '';

          runtimeInputs = [
            pkgs.nix
          ];
        };
        niks3-s3 = {
          files."access-key" = {
            secret = true;
            owner = cfg.user;
            inherit (cfg) group;
          };
          files."secret-key" = {
            secret = true;
            owner = cfg.user;
            inherit (cfg) group;
          };
          script = ''
            echo "niks3-s3 credentials are populated by terraform, not generated" >&2
            exit 1
          '';
        };
      };
    };
}
