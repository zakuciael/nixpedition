{ self, inputs, ... }:
{
  hci-effects =
    {
      lib,
      config',
      hci-effects,
      pkgs,
      system,
      ...
    }:
    let
      inherit (lib)
        concatMapAttrsStringSep
        concatStringsSep
        escapeShellArgs
        filterAttrs
        mapAttrs
        ;

      knownHostsName = "deploy.known_hosts";
      audience = "clan-defer-restart";

      # The effect shares the runner's network namespace. Use its local API
      # for both requests because Cloudflare can reject Python clients.
      runner =
        deferRestarts
        |> lib.attrNames
        |> lib.findSingle (name: deferRestarts.${name}.nixbot) (throw "No deployment host runs NixBot") (
          throw "Multiple deployment hosts run NixBot"
        );
      nixbotPort = self.nixosConfigurations.${runner}.config.services.nixbot.port;

      # The token identifies the build, even when NixBot reused a PR build
      # for a different commit. Only the public run path leaves the sandbox.
      findDeployRun = pkgs.writers.writePython3Bin "find-deploy-run" { } ''
        import base64
        import json
        import os
        import subprocess
        import urllib.request

        api = "http://127.0.0.1:${toString nixbotPort}/api"
        os.environ["no_proxy"] = "127.0.0.1"
        os.environ["NIXBOT_ID_TOKEN_REQUEST_URL"] = api + "/v1/id-token"
        token = subprocess.check_output(["nixbot-id-token", "${audience}"])
        payload = token.split(b".")[1]
        identity = json.loads(base64.urlsafe_b64decode(payload + b"=="))
        repo = identity["forge"] + "/" + identity["repository"]
        repo_api = api + "/repos/" + repo


        def get(path):
            with urllib.request.urlopen(repo_api + path, timeout=5) as response:
                return json.load(response)


        # The API addresses builds by repository number, not global ID.
        page = 1
        while True:
            builds = get(f"/builds?page={page}")
            build = next((b for b in builds["items"]
                          if b["id"] == identity["build_id"]), None)
            if build:
                break
            if not builds["has_next"]:
                raise SystemExit("Cannot find the NixBot deployment build")
            page += 1

        details = get(f"/builds/{build['number']}")
        runs = [r["id"] for r in details["effects"]
                if r["kind"] == "push" and r["name"] == identity["effect"]
                and r["status"] == "running"]
        if len(runs) != 1:
            raise SystemExit("Cannot identify a unique running deployment effect")
        print(f"{repo}/effects/runs/{runs[0]}")
      '';

      tfCfg = config'.terranix.terranixConfigurations.nixpedition;
      tfBinaryName = tfCfg.result.terraformWrapper.meta.mainProgram;

      terraformScript = pkgs.writeShellApplication {
        name = "nixpedition-apply";
        runtimeInputs = [ tfCfg.result.terraformWrapper ];

        text = /* bash */ ''
          mkdir -p ${tfCfg.workdir}
          ln -sf ${tfCfg.result.terraformConfiguration} ${tfCfg.workdir}/config.tf.json

          ${tfBinaryName} init
          ${tfBinaryName} apply -auto-approve
        '';
      };

      deferRestarts =
        self.nixosConfigurations
        |> mapAttrs (
          _: nixos:
          let
            cfg = nixos.config.clan.core.deployment;
            net = nixos.config.clan.core.networking;
          in
          {
            units = cfg.deferredServices;
            nixbot = nixos.config.services.nixbot.enable or false;
            inherit (net) targetHost;
            include = !cfg.requireExplicitUpdate && net.targetHost != null && cfg.deferredServices != [ ];
          }
        )
        |> filterAttrs (_: m: m.include)
        |> mapAttrs (_: m: { inherit (m) units targetHost nixbot; });

      sshRemote =
        targetHost: remoteCommands:
        let
          matched = builtins.match "([^@]+)@([^:]+):([0-9]+)" targetHost;
          user = builtins.elemAt matched 0;
          host = builtins.elemAt matched 1;
          port = builtins.elemAt matched 2;
        in
        hci-effects.ssh {
          destination = "${user}@${host}";
          sshOptions = "-o BatchMode=yes -o StrictHostKeyChecking=accept-new -p ${port}";
        } remoteCommands;

      # A detached systemd lock holder survives a killed runner. Instead, the
      # remote shell holds the flock until the effect closes the SSH input pipe.
      # Only the queued restart job needs to survive the session.
      holdDeferredRestarts =
        deferRestarts
        |> concatMapAttrsStringSep "\n" (
          machine:
          {
            targetHost,
            units,
            nixbot,
          }:
          /* bash */ ''
            echo "Holding defer-restart flock on ${machine}"
            coproc hold_${machine} {
              ${sshRemote targetHost ''
                set -eu
                mkdir -p /run/clan-defer-restart
                exec 9>/run/clan-defer-restart/deploy.lock
                flock -n 9
                old=$(readlink -e /run/current-system)
                echo held
                read -r request run
                test "$request" = schedule
                before=()
                ${lib.optionalString nixbot ''
                  if [[ "$run" != local ]]; then
                    before=(--before /run/current-system/sw/bin/nixbot-wait-for-deploy "$run")
                  fi
                ''}
                /run/current-system/sw/bin/clan-defer-restart schedule "''${before[@]}" --old "$old" ${escapeShellArgs units}
                echo scheduled
                cat >/dev/null
              ''}
            }
            read -r -t 120 reply <&"''${hold_${machine}[0]}"
            test "$reply" = held
          ''
        );

      scheduleDeferredRestarts =
        deferRestarts
        |> concatMapAttrsStringSep "\n" (
          machine:
          { units, ... }:
          /* bash */ ''
            echo "Scheduling deferred restart on ${machine}: ${units |> concatStringsSep ", "}"
            echo "schedule $deployRun" >&"''${hold_${machine}[1]}"
            read -r -t 30 reply <&"''${hold_${machine}[0]}"
            test "$reply" = scheduled
          ''
        );
    in
    {
      jobs = {
        deploy = {
          on.push = {
            branches = [ "main" ];
          };

          effect = hci-effects.mkEffect {
            name = "deploy";
            lock = "production";
            idTokenAudiences = [ audience ];

            checkout = true;
            inputs = [
              inputs.clan-core.packages.${system}.clan-cli
              terraformScript

              pkgs.openssh
              pkgs.git
            ];

            # Envs
            NIX_CONFIG = "experimental-features = nix-command flakes pipe-operators";
            TF_INPUT = "false";
            CLAN_NO_COMMIT = "1";

            secretsMap = {
              "ssh" = "ci-ssh-keys";
              "age" = "ci-age-key";
              "git-author" = "git-author";
            };

            getStateScript = ''
              mkdir -p ~/.ssh
              getStateFile "${knownHostsName}" ~/.ssh/known_hosts
              touch ~/.ssh/known_hosts
            '';
            putStateScript = ''
              putStateFile "${knownHostsName}" ~/.ssh/known_hosts
            '';

            userSetupScript = /* bash */ ''
              writeAgeKey
              writeSSHKey
              setupGit
            '';

            effectScript = /* bash */ ''
              # Local nbo runs have no NixBot result to persist. Resolve a
              # hosted run before making any changes to the deployment.
              deployRun=local
              if [[ -n "''${NIXBOT_API_TOKEN:-}" ]]; then
                deployRun=$(${lib.getExe findDeployRun})
              fi

              # Open SSH before activation. The old sshd may reject new
              # logins once the switch replaces its configuration.
              ${holdDeferredRestarts}

              echo "Applying Terraform configuration"
              ${lib.getExe terraformScript}

              echo "Checking and commiting secrets"
              git add vars/ sops/
              if ! git diff --cached --quiet; then
                git commit -m "chore(vars): sync secrets from terraform"
                git push origin HEAD:refs/heads/main
              fi

              echo "Updating clan machines"
              clan machines update \
                --host-key-check accept-new

              # Queue changed units on the existing sessions. Each systemd
              # job waits for the effect to release its host lock.
              ${scheduleDeferredRestarts}
            '';
          };
        };
      };
    };
}
