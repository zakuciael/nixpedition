{ inputs, ... }:
{
  hci-effects =
    {
      config,
      hci-effects,
      pkgs,
      system,
      ...
    }:
    {
      jobs.terranix-plan = {
        on.pull_request = {
          branches = [ "main" ];
          permission = "write";
          status = "succeeded";
        };

        effect = hci-effects.mkEffect {
          name = "terranix-plan";
          lock = "production";
          checkout = true;
          inputs = [
            inputs.clan-core.packages.${system}.clan-cli
            pkgs.gnutar
            pkgs.gzip
            pkgs.age
            pkgs.git
            pkgs.gh
            pkgs.nix
          ];
          NIX_CONFIG = "experimental-features = nix-command flakes pipe-operators";
          CLAN_NO_COMMIT = "1";
          secretsMap = {
            age = "ci-age-key";
            github.type = "GitToken";
          };

          effectScript = /* bash */ ''
            ${config.terranix.setup}
            pr=$NIXBOT_PR_NUMBER
            head=$NIXBOT_PR_HEAD
            base=${config.repo.rev}
            # The event filter accepts the actor OR the author. A maintainer
            # labelling an untrusted PR must never give its code the CI key.
            jq -e --arg rev "$rev" '
              .pullRequest | .isFork == false and .headRev == $rev and
              (.author.permission == "write" or .author.permission == "admin")
            ' "$NIXBOT_EVENT_JSON" >/dev/null
            ${config.terranix.storage}
            built=$(jq -er .build.rev "$NIXBOT_EVENT_JSON")
            test "$(git rev-parse "$built^{tree}")" = "$tree"
            git merge-base --is-ancestor "$base" "$head"
            checkPullRequest() {
              GH_TOKEN=$(readSecretString github .token) gh api "repos/$repo/pulls/$pr" |
                jq -e --arg repo "$repo" --arg head "$head" --arg base "$base" '
                  .state == "open" and .head.repo.full_name == $repo and
                  .head.sha == $head and .base.sha == $base and .base.ref == "main"
                ' >/dev/null
            }
            checkPullRequest

            flake="git+file://$PWD?ref=HEAD&rev=$head"
            failPlan() {
              echo "Terranix $1 failed." >&2
              checkPullRequest
              printf 'Global Terranix plan failed for %s. Wait for a successful plan before merging.\n' "$head" |
                nixbot-pr-comment --replace-marker ${config.terranix.marker} ||
                echo "Could not publish the Terranix failure comment." >&2
              : > "$planDir/invalid"
              putStateFile "terranix-$pr.age" "$planDir/invalid"
              exit 1
            }
            inputs="$planDir/inputs"
            nix build --no-update-lock-file --out-link "$inputs" \
              "$flake#checks.${system}.terranix-plan-inputs" >/dev/null 2>&1 || failPlan build

            writeAgeKey
            ${config.terranix.prepare}
            "$tofu" init -input=false -lockfile=readonly \
              >/dev/null 2>/dev/null || failPlan init
            "$tofu" plan -input=false -out="$planDir/plan" \
              >/dev/null 2>/dev/null || failPlan plan
            runDir=$planDir
            echo "$tree" > "$planDir/trees"
            jq -nc --argjson number "$pr" --arg head "$head" \
              '{number:null,layers:[{number:$number,head:$head}]}' > "$planDir/stack"
            "$tofu" show -json "$runDir/plan" > "$runDir/snapshot" 2>/dev/null || failPlan review
            ${config.terranix.plan.publish}
          '';
        };
      };
    };
}
