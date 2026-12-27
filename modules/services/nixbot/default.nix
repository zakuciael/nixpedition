{ inputs, ... }:
let
  withDeploymentPins =
    package:
    package.overridePythonAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./deployment-pins.patch ];
      postPatch = (old.postPatch or "") + ''
        cp ${./deployment_pins.py} nixbot/deployment_pins.py
      '';
    });
in
{
  perSystem =
    { inputs', pkgs, ... }:
    let
      bot = withDeploymentPins inputs'.nixbot.packages.nixbot;
    in
    {
      checks.nixbot-deployment-pins = bot.overridePythonAttrs (old: {
        nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
          pkgs.git
          pkgs.postgresql.out
          bot.pythonModule.pkgs.pytest
          bot.pythonModule.pkgs.pytest-asyncio
          bot.pythonModule.pkgs.pytest-timeout
        ];
        preBuild = ''
          export HOME=$(mktemp -d)
          cp ${./test_deployment_pins.py} nixbot/tests/test_deployment_pins.py
          python -m pytest -o addopts= -v nixbot/tests/test_{deployment_pins,webhooks,post_build}.py
        '';
      });
    };

  flake-file.inputs.nixbot = {
    url = "github:Mic92/nixbot";
    inputs = {
      nixpkgs.follows = "nixpkgs";
      treefmt-nix.follows = "treefmt-nix";
    };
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

      # DetSys nej for eval; nixpkgs nix for the CLI nixbot puts on PATH.
      # Determinate Nix breaks `nix flake archive --dry-run` on unlocked
      # worktrees ("cannot compute store path for unlocked input"), which
      # nixbot uses to GC-root flake inputs after prefetch.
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
              # A push can reuse a PR build without running any postBuildSteps.
              # Queue deployment pins from the server's aggregate result instead.
              nixbot =
                let
                  package = inputs'.nixbot.packages.nixbot;
                in
                if !config.services.niks3.enable then package else withDeploymentPins package;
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

            github = {
              enable = true;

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
          };
        }
        (
          let
            niks3Cfg = config.services.niks3;
          in
          mkIf niks3Cfg.enable {
            services.nixbot = {
              niks3 = {
                enable = true;
                inherit (niks3Cfg) serverUrl package;
                authTokenFile = niks3Cfg.apiTokenFile;
              };

              # Keep the existing main and testing pins after successful
              # host-system builds. Gating lives in the script; failures fail
              # the attr (publication is a gate).
              postBuildSteps = [
                {
                  name = "Pin NixOS host to niks3";
                  environment = {
                    NIKS3_SERVER_URL = niks3Cfg.serverUrl;
                    NIKS3_AUTH_TOKEN_FILE = "/run/credentials/nixbot.service/niks3-auth-token";

                    ATTR = interpolate "%(prop:attr)s";
                    BRANCH_PUSH = interpolate "%(prop:branch_push)s";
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
