{
  # The PR job reads this manifest from the reviewed checkout. Apply uses
  # the same derivation from the merged configuration.
  perSystem =
    { config, pkgs, ... }:
    let
      tfCfg = config.terranix.terranixConfigurations.nixpedition;
    in
    {
      checks.terranix-plan-inputs = pkgs.writeText "terranix-plan-inputs.json" (
        builtins.toJSON {
          inherit (tfCfg) workdir;
          inherit (tfCfg.result) terraformConfiguration;
          executable = pkgs.lib.getExe tfCfg.result.terraformWrapper;
        }
      );
    };

  hci-effects =
    { lib, config, ... }:
    let
      # Each script has one owner. The jobs determine execution order.
      internalString = lib.mkOption {
        type = lib.types.str;
        internal = true;
      };
    in
    {
      options.terranix = {
        marker = internalString;
        setup = internalString;
        prepare = internalString;
        runtime = internalString;
        storage = internalString;
        plan = {
          stack = internalString;
          generate = internalString;
          check = internalString;
          report = internalString;
          publish = internalString;
        };
      };

      config.terranix = {
        marker = "terranix-plan";

        # Run in a clean checkout and discard plaintext on every exit.
        setup = /* bash */ ''
          set -eo pipefail
          umask 077
          planDir=$(mktemp -d)
          trap 'rm -rf "$planDir"' EXIT
          repo=$HERCULES_CI_PROJECT_PATH
          test "$repo" = zakuciael/nixpedition
          changes=$(git status --porcelain)
          test -z "$changes"
          rev=$(git rev-parse HEAD)
          export TF_WORKSPACE=default
        '';

        prepare = /* bash */ ''
          tofu=$(jq -er .executable "$inputs")
          workdir=$(jq -er .workdir "$inputs")
          config=$(jq -er .terraformConfiguration "$inputs")
          mkdir -p "$(dirname "$workdir")"
          mkdir "$workdir"
          ln -s "$config" "$workdir/config.tf.json"
        '';

        # OpenTofu must see the exact inputs used for planning in a fresh checkout.
        runtime = /* bash */ ''
          {
            printf '%s\n' "$TF_WORKSPACE"
            sha256sum < "$inputs"
            sha256sum < "$config"
            sha256sum < "$workdir/.terraform.lock.hcl"
          } > "$planDir/runtime"
        '';

        # Authenticate the whole encrypted bundle and its public comment before
        # opening any member. A command response has a different NixBot marker.
        storage = /* bash */ ''
          api() {
            GH_TOKEN=$(readSecretString github .token) gh api -H "X-GitHub-Api-Version: 2026-03-10" "$@"
          }

          digest() {
            {
              printf '%s\n' "$repo" "$1"
              sha256sum < "$2/plan.age"
              sha256sum < "$2/summary"
            } | sha256sum | cut -d' ' -f1
          }

          planComments() {
            api --paginate --slurp "repos/$repo/issues/$1/comments?per_page=100" |
              jq -e --arg bot "$(readSecretString git-author .username)" '
                [.[][] | select(.user.login == $bot and .user.type == "Bot" and
                  (.body | endswith("<!-- nixbot:${config.terranix.marker} -->")))]'
          }
        '';
      };
    };
}
