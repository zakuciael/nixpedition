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

      inherit (host.constants.services.nixbot)
        domain
        build
        eval
        github
        ;
      niks3 = host.constants.services.nixbot.niks3 or { };

      # Only resolve deployed Clan secrets. The public reference never contains
      # the token itself, and systemd reads the file when NixBot starts.
      uploadToken =
        let
          parts = builtins.match "([^/]+)/([^/]+)" niks3.tokenRef;
          generator = builtins.elemAt parts 0;
          file = builtins.elemAt parts 1;
          token = config.clan.core.vars.generators.${generator}.files.${file};
        in
        assert lib.assertMsg (parts != null) "Expected generator/file in nixbot niks3.tokenRef";
        assert lib.assertMsg (
          token.secret && token.deploy && token.neededFor == "services"
        ) "NixBot's niks3.tokenRef must reference a deployed service secret";
        token.path;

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
            clan.core.vars.generators.nixbot-access-tokens = {
              prompts = lib.mkForce { };
              script = lib.mkForce ''
                echo '# No private inputs in the VM' > "$out/nix.conf"
              '';
            };

            networking.firewall.allowedTCPPorts = [ config.services.nixbot.port ];
            services.nixbot = {
              useHTTPS = lib.mkForce false;
              github.enable = lib.mkForce false;
              niks3.enable = lib.mkForce false;
            };
          };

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

            # Disable nginx since it's enabled when using `useHTTPS` option
            nginx.enable = false;

            buildSystems = build.systems |> (v: if builtins.isList v then v else lib.toList v);
            buildConcurrency = build.concurrency;

            evalWorkerCount = eval.worker_count;
            evalMaxMemorySize = eval.memory_limit;

            github.enable = true;

            niks3 = {
              enable = niks3.enable or false;
              inherit (niks3) serverUrl;
              package = inputs'.niks3.packages.default;
              authTokenFile = uploadToken;
            };
          };
        }
        (mkIf config.services.nixbot.github.enable {
          services.nixbot = {
            # Users in this list are allowed to trigger builds and change settings.
            admins = [
              "github:zakuciael"
              "github:Wittano"
            ];

            github = {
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
        })
      ];
    };
}
