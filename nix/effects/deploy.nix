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
            units = cfg.deferRestart;
            inherit (net) targetHost;
            include = !cfg.requireExplicitUpdate && net.targetHost != null && cfg.deferRestart != [ ];
          }
        )
        |> filterAttrs (_: m: m.include)
        |> mapAttrs (_: m: { inherit (m) units targetHost; });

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
                read -r request
                test "$request" = schedule
                /run/current-system/sw/bin/clan-defer-restart schedule --old "$old" ${escapeShellArgs units}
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
            echo "schedule" >&"''${hold_${machine}[1]}"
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
