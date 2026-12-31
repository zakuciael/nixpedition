{ inputs, ... }:
let
  pullRequest = {
    permission = "write";
  };
in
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
        on = {
          comment = pullRequest // {
            commands = [ "plan" ];
          };
          pull_request = pullRequest // {
            status = "succeeded";
          };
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
            git-author = "git-author";
            github.type = "GitToken";
          };

          effectScript = /* bash */ ''
            ${config.terranix.setup}
            pr=$NIXBOT_PR_NUMBER
            head=$NIXBOT_PR_HEAD
            test "$head" = "$rev"
            base=${config.repo.rev}
            # NixBot checks only the commenter for commands. A trusted actor
            # must never give an untrusted PR access to the CI key.
            jq -e --arg rev "$rev" '.pullRequest.headRev == $rev' "$NIXBOT_EVENT_JSON" >/dev/null
            if ! jq -e '
              .pullRequest | .isFork == false and
              (.author.permission == "write" or .author.permission == "admin")
            ' "$NIXBOT_EVENT_JSON" >/dev/null; then
              if [[ $NIXBOT_EVENT_KIND == comment ]]; then
                echo 'Terranix previews require a PR from this repository and an author with write access.' |
                  nixbot-pr-comment --replace-marker terranix-plan-help
              fi
              exit 1
            fi
            ${config.terranix.storage}
            if [[ $NIXBOT_EVENT_KIND != comment ]]; then
              built=$(jq -er .build.rev "$NIXBOT_EVENT_JSON")
              test "$(git rev-parse "$built^{tree}")" = "$(git rev-parse 'HEAD^{tree}')"
            fi
            ${config.terranix.plan.stack}
            ${config.terranix.plan.check}
            if [[ $NIXBOT_EVENT_KIND == pull_request ]]; then startPlanCheck; fi

            failPlan() {
              echo "Terranix $1 failed." >&2
              checkPullRequest
              if [[ -n $preview ]]; then
                echo "Terranix preview failed. The saved plan is unchanged." |
                  nixbot-pr-comment --replace-marker "terranix-preview-$preview"
                exit 1
              fi
              printf 'Global Terranix plan failed for %s. Wait for a successful plan before merging.\n' "$head" |
                nixbot-pr-comment --replace-marker ${config.terranix.marker} ||
                echo "Could not publish the Terranix failure comment." >&2
              : > "$planDir/invalid"
              putStateFile "terranix-$pr.age" "$planDir/invalid"
              exit 1
            }
            ${config.terranix.plan.generate}
            ${config.terranix.plan.publish}
            finishPlanCheck success "The encrypted plan is saved and its review is posted."
            trap 'rm -rf "$planDir"' EXIT
          '';
        };
      };
    };
}
