{
  services.nixbot.nixos =
    { config, pkgs, ... }:
    let
      # The effect releases its SSH lock before NixBot commits the result.
      # Read the public run on loopback so this job needs no effect credentials
      # and does not depend on Traefik surviving the switch.
      waitForDeploy = pkgs.writeShellApplication {
        name = "nixbot-wait-for-deploy";
        runtimeInputs = [
          pkgs.curl
          pkgs.jq
          pkgs.coreutils
        ];
        text = ''
          run=$1
          url="http://127.0.0.1:${toString config.services.nixbot.port}/api/repos/$run"
          echo "Waiting for NixBot to save $run"
          while (( SECONDS < 30 )); do
            if ! result=$(curl -fs --max-time 2 "$url"); then
              sleep 1
              continue
            fi
            status=$(jq -er --arg id "''${run##*/}" '
              select((.id | tostring) == $id and .kind == "push")
              | if .finished_at then .status else "running" end
            ' <<< "$result")
            case "$status" in
              succeeded) exit 0 ;;
              running) sleep 0.25 ;;
              *) echo "NixBot reported $status. Skipping restarts." >&2; exit 1 ;;
            esac
          done
          echo "Timed out waiting for $run. Skipping restarts." >&2
          exit 1
        '';
      };
    in
    {
      # Keep the runner alive until it saves the deployment result.
      clan.core.deployment.deferRestart = [ "nixbot" ];
      environment.systemPackages = [ waitForDeploy ];
    };
}
