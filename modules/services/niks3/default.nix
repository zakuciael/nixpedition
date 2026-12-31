{
  inputs,
  ...
}:
{
  flake-file.inputs.niks3 = {
    url = "github:Mic92/niks3";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  services.niks3.nixos =
    {
      host,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (host.constants.services.niks3)
        domain
        cacheDomain
        github
        nixbot
        port
        s3
        ;

      audience = config.services.niks3.serverUrl;
      # Niks3 treats claim values and pin names as glob patterns.
      githubOwnerPattern = "[A-Za-z0-9-]+";

      # NixBot strips trailing slashes before it sets the token's issuer.
      issuer = nixbot.issuer |> builtins.match "(.*[^/])/*" |> builtins.head;
    in
    {
      imports = [ inputs.niks3.nixosModules.default ];

      # Keep the binary cache available for uploads throughout deployment.
      clan.core.deployment.deferRestart = [ "niks3" ];

      virtualisation.vmVariant =
        { config, ... }:
        let
          cfg = config.services.niks3;
          url = "http://127.0.0.1:${toString port}";
        in
        {
          # Terraform supplies these credentials on the host. The VM uses local S3.
          clan.core.vars.generators.niks3-s3 = {
            runtimeInputs = [ pkgs.openssl ];
            script = lib.mkForce ''
              openssl rand -hex 16 | tr -d '\n' > "$out/access-key"
              openssl rand -hex 32 | tr -d '\n' > "$out/secret-key"
            '';
          };

          networking.firewall.allowedTCPPorts = [ port ];
          environment.systemPackages = [ cfg.package ];
          services.niks3 = {
            httpAddr = "0.0.0.0:${toString port}";
            serverUrl = lib.mkForce url;
            cacheUrl = lib.mkForce url;
            readProxy.enable = lib.mkForce true;
            oidc.providers = lib.mkForce { };
            abortIncompleteUploadsDays = 0;
            s3 = {
              endpoint = lib.mkForce "127.0.0.1:9000";
              bucket = lib.mkForce "vm-cache";
              region = lib.mkForce "us-east-1";
              useSSL = lib.mkForce false;
            };
          };

          # Serve the guest's own cache directory using the same SOPS credentials as niks3.
          systemd.services = {
            niks3 = {
              requires = [ "vm-s3.service" ];
              after = [ "vm-s3.service" ];
            };
            vm-s3 = {
              serviceConfig = {
                DynamicUser = true;
                StateDirectory = "vm-s3";
                LoadCredential = [
                  "access:${cfg.s3.accessKeyFile}"
                  "secret:${cfg.s3.secretKeyFile}"
                ];
              };
              script = ''
                mkdir -p "$STATE_DIRECTORY/${cfg.s3.bucket}"
                export RCLONE_AUTH_KEY="\"$(cat "$CREDENTIALS_DIRECTORY/access"),$(cat "$CREDENTIALS_DIRECTORY/secret")\""
                exec ${lib.getExe pkgs.rclone} --config /dev/null serve s3 "$STATE_DIRECTORY" --addr ${cfg.s3.endpoint}
              '';
            };
          };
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

        oidc.providers = {
          github = {
            inherit audience;
            issuer = "https://token.actions.githubusercontent.com";
            boundClaims.repository_owner =
              github.repositoryOwners
              |> lib.toList
              |> map (
                owner:
                assert lib.assertMsg (
                  builtins.match githubOwnerPattern owner != null
                ) "Expected an exact GitHub owner in github.repositoryOwners";
                owner
              );
          };

          nixbot = {
            inherit audience issuer;
            # Fetch keys on first use so niks3 can start while NixBot is down.
            jwksUrl = "${issuer}/.well-known/jwks.json";

            # build_finished also covers PRs. Each effect must check the event
            # and the current main revision before requesting a cache token.
            rules =
              nixbot.pinRepositories
              |> lib.toList
              |> map (
                repository:
                assert lib.assertMsg (
                  builtins.match "${githubOwnerPattern}/[A-Za-z0-9._-]+" repository != null
                ) "Expected an exact GitHub owner/repository in nixbot.pinRepositories";
                {
                  boundClaims = {
                    repository = [ repository ];
                    forge = [ "github" ];
                    event = [ "build_finished" ];
                  };
                  scopes = [ "write" ];
                  pins = [ "${lib.replaceStrings [ "/" ] [ "." ] repository}.deploy.*" ];
                }
              );
          };
        };
      };
    };
}
