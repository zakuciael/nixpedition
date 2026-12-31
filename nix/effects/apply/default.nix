{ inputs, ... }:
{
  hci-effects =
    {
      config,
      config',
      hci-effects,
      pkgs,
      system,
      ...
    }:
    {
      jobs.terranix-apply = {
        on.push.branches = [ "main" ];

        effect = hci-effects.mkEffect {
          name = "terranix-apply";
          lock = "production";
          checkout = true;
          inputs = [
            inputs.clan-core.packages.${system}.clan-cli
            pkgs.gnutar
            pkgs.gzip
            pkgs.age
            pkgs.gh
            pkgs.git
          ];
          NIX_CONFIG = "experimental-features = nix-command flakes pipe-operators";
          TF_INPUT = "false";
          CLAN_NO_COMMIT = "1";
          secretsMap = {
            age = "ci-age-key";
            git-author = "git-author";
            github.type = "GitToken";
          };

          userSetupScript = /* bash */ ''
            writeAgeKey
            setupGit
          '';

          effectScript = /* bash */ ''
            ${config.terranix.setup}
            ${config.terranix.storage}
            ${config.terranix.apply.verify}
            inputs=${config'.checks.terranix-plan-inputs}
            ${config.terranix.prepare}
            # Provider errors can contain credentials. Keep only encrypted failure logs.
            saveFailure() {
              local name="terranix-$1-$rev.log.gz.age"
              echo "Terranix $1 failed. Inspect state before preparing a new plan." >&2
              gzip -c "$planDir/log" | age -r "$(readSecretString age .publicKey)" -o "$planDir/$name"
              putStateFile "$name" "$planDir/$name"
              echo "Encrypted diagnostics saved in NixBot state at $name." >&2
              exit 1
            }
            "$tofu" init -input=false -lockfile=readonly > "$planDir/log" 2>&1 || saveFailure init

            ${config.terranix.runtime}
            cmp -s "$planDir/runtime" "$planDir/top/runtime" || {
              echo "Terranix inputs differ from the reviewed plan" >&2
              exit 1
            }
            test "$(api "repos/$repo/git/ref/heads/main" --jq .object.sha)" = "$rev" ||
              reject "Main moved before apply."

            # A partial apply must not replay automatically.
            : > "$planDir/consumed"
            putStateFile "terranix-$pr.age" "$planDir/consumed"
            "$tofu" apply -input=false "$planDir/top/plan" > "$planDir/log" 2>&1 || saveFailure apply

            # Only the provisioners' generated files can skip CI.
            git add -- vars/ sops/
            if ! git diff --cached --quiet -- vars/ sops/; then
              git commit --only -m "chore(vars): sync secrets from Terraform [skip ci]" -- vars/ sops/
              if ! git push origin HEAD:refs/heads/main >/dev/null 2>&1; then
                # The runner discards this checkout. A new plan may not
                # rerun the provisioners that generated these secrets.
                git diff --binary "$rev" HEAD -- vars/ sops/ |
                  age -r "$(readSecretString age .publicKey)" -o "$planDir/sync.age"
                putStateFile "terranix-sync-$rev.age" "$planDir/sync.age"
                echo "Secret push failed. Recover the encrypted patch before retrying." >&2
                exit 1
              fi
            fi

            # Publish the merge and its deployable revision only on success.
            git rev-parse "$rev" HEAD > "$planDir/revisions"
            putStateFile "${config.terranix.revisions}" "$planDir/revisions"
          '';
        };
      };
    };
}
