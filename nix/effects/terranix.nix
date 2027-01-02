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
        revisions = internalString;
        plan = {
          stack = internalString;
          generate = internalString;
          check = internalString;
          report = internalString;
          publish = internalString;
        };
        apply.verify = internalString;
      };

      config.terranix = {
        marker = "terranix-plan";
        revisions = "terranix-deploy";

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

          loadPlan() {
            local number=$1 dest=$2
            mkdir "$dest" || return 1
            getStateFile "terranix-$number.age" "$dest/plan.age"
            test -s "$dest/plan.age" || return 1
            planComments "$number" | jq -e '
              select(length == 1 and (.[0].updated_at | type == "string"))
              | .[0] | {updated_at, body}
            ' > "$dest/comment.json" || return 1
            jq -er .body "$dest/comment.json" > "$dest/comment" || return 1
            head -n -2 "$dest/comment" > "$dest/summary" || return 1
            digest "$number" "$dest" > "$dest/proof" || return 1
            test "$(tail -n 2 "$dest/comment" | head -n 1)" = "<!-- terranix-sha256:$(cat "$dest/proof") -->" || return 1
            age -d -i "$HOME/.config/sops/age/keys.txt" "$dest/plan.age" |
              tar -xzf - -C "$dest" plan runtime base stack trees || return 1
            jq -e --argjson number "$number" '.layers[-1].number == $number' "$dest/stack" >/dev/null
          }
        '';
      };
    };
}
