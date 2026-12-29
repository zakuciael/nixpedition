{ inputs, ... }:
{
  flake-file.inputs.nixbot = {
    url = "github:Mic92/nixbot";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  services.nixbot.nixos =
    {
      host,
      config,
      lib,
      pkgs,
      inputs',
      ...
    }:
    let
      inherit (lib) mkIf mkMerge;
      inherit (inputs.nixbot.lib) interpolate;

      inherit (host.constants.services.nixbot)
        domain
        build
        eval
        github
        ;

      # NixBot puts nix-eval-jobs.nix on PATH. The Determinate evaluator
      # lacks that attribute, and its CLI fails `nix flake archive --dry-run`
      # on unlocked worktrees. Drop the override once the evaluator exposes
      # a CLI that passes NixBot's prefetch tests for locked and unlocked inputs.
      determinate-nix-eval-jobs = pkgs.determinate-nix-eval-jobs.overrideAttrs (old: {
        passthru = (old.passthru or { }) // {
          nix = pkgs.nixVersions.latest;
        };
      });
    in
    {
      imports = [ inputs.nixbot.nixosModules.nixbot ];

      config = mkMerge [
        {
          virtualisation.vmVariant = {
            clan.core.vars.generators = {
              nixbot-access-tokens = {
                prompts = lib.mkForce { };
                script = lib.mkForce ''
                  echo '# No private inputs in the VM' > "$out/nix.conf"
                '';
              };
              nixbot-github-app-private-key = {
                prompts = lib.mkForce { };
                runtimeInputs = [ pkgs.openssl ];
                script = lib.mkForce ''
                  openssl genrsa -traditional -out "$out/private_key" 2048
                '';
              };
              nixbot-github-oauth-secret = {
                prompts = lib.mkForce { };
                runtimeInputs = [ pkgs.openssl ];
                script = lib.mkForce ''
                  openssl rand -hex 20 | tr -d '\n' > "$out/secret"
                '';
              };
            };

            networking.firewall.allowedTCPPorts = [ config.services.nixbot.port ];
            services.nixbot = {
              domain = lib.mkForce "localhost";
              useHTTPS = lib.mkForce false;
              github.enable = lib.mkForce false;
            };
          };

          # Keep Nixbot service through activation; restart after deploy.
          clan.core.deployment.deferRestart = [ "nixbot" ];

          nix = {
            settings.trusted-users = [ "nixbot" ];

            # Readable by the nixbot user; survives prefetch's NIX_CONFIG override
            # of netrc-file (access-tokens stay from the system nix.conf).
            extraOptions = ''
              !include ${config.clan.core.vars.generators.nixbot-access-tokens.files."nix.conf".path}
            '';
          };

          services.nixbot = {
            enable = true;
            inherit domain;
            useHTTPS = true;

            packages = {
              inherit (inputs'.nixbot.packages) nixbot;
              nix-eval-jobs = determinate-nix-eval-jobs;
            };

            # Users in this list are allowed to trigger builds and change settings.
            admins = [
              "github:zakuciael"
              "github:Wittano"
            ];

            # Disable nginx since it's enabled when using `useHTTPS` option
            nginx.enable = false;

            buildSystems = build.systems |> (v: if builtins.isList v then v else lib.toList v);
            buildConcurrency = build.concurrency;

            evalWorkerCount = eval.worker_count;
            evalMaxMemorySize = eval.memory_limit;

            github.enable = true;
          };
        }
        (mkIf config.services.nixbot.github.enable {
          services.nixbot.github = {
            # GitHub App configuration.
            appId = github.app_id;
            appSecretKeyFile =
              config.clan.core.vars.generators.nixbot-github-app-private-key.files.private_key.path;

            # The webhook secret configured in the GitHub App settings.
            webhookSecretFile = config.clan.core.vars.generators.nixbot-webhook-secret.files.secret.path;
            #  OAuth credentials for the login button (from the same GitHub App).
            oauthId = github.oauth_id;
            oauthSecretFile = config.clan.core.vars.generators.nixbot-github-oauth-secret.files.secret.path;

            # All repositories with this topic will be built.
            topic = "nixbot";
          };
        })
        (
          let
            niks3Cfg = config.services.niks3;
          in
          mkIf niks3Cfg.enable {
            # Needed to read the niks3 API token
            users.users.nixbot.extraGroups = [ niks3Cfg.group ];

            services.nixbot = {
              niks3 = {
                enable = true;
                inherit (niks3Cfg) serverUrl package;
                authTokenFile = niks3Cfg.apiTokenFile;
              };

              # Publish <project>.<channel>.<hostname> pins after successful
              # host-system builds. Gating lives in the script; failures fail
              # the attr (publication is a gate).
              postBuildSteps = [
                {
                  name = "Pin NixOS host to niks3";
                  environment = {
                    NIKS3_SERVER_URL = niks3Cfg.serverUrl;
                    NIKS3_AUTH_TOKEN_FILE = niks3Cfg.apiTokenFile;

                    ATTR = interpolate "%(prop:attr)s";
                    BRANCH = interpolate "%(prop:branch)s";
                    DEFAULT_BRANCH = interpolate "%(prop:default_branch)s";
                    OUT_LINK = interpolate "%(prop:out_link)s";
                    PROJECT = interpolate "%(prop:project)s";
                  };
                  command = [ (lib.getExe pkgs.niks3-pin-host-system) ];
                  warnOnly = false;
                }
              ];
            };
          }
        )
      ];
    };
}
