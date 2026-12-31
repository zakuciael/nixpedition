{
  hci-effects =
    { config, system, ... }:
    {
      terranix.plan.generate = /* bash */ ''
        # A current-PR preview needs a fresh baseline, including for the bottom
        # PR where main can have drift. Never read a saved deployment plan.
        checkout=$PWD
        revisions=("$head")
        if [[ $preview == current ]]; then
          parent=$(jq -r '.layers[-2].number // 0' "$planDir/stack")
          parentHead=$(jq -r --arg base "$base" '.layers[-2].head // $base' "$planDir/stack")
          if [[ $parent != 0 ]]; then
            # The parent runs its own wrapper with credentials. Check its
            # author's permissions independently of the command's author.
            denied="The parent PR must have a trusted author for this comparison."
            author=$(jq -er --argjson n "$parent" '.pull_requests[] | select(.number == $n)
              | .user.login | strings | select(test("^[a-zA-Z0-9-]+$"))' "$planDir/response") ||
              unavailable "$denied"
            api "repos/$repo/collaborators/$author/permission" |
              jq -e '.permission == "admin" or .permission == "write"' >/dev/null ||
              unavailable "$denied"
          fi
          revisions=("$parentHead" "$head")
        fi

        for revision in "''${revisions[@]}"; do
          cd "$checkout"
          runDir="$planDir/$revision"
          mkdir "$runDir"
          if [[ $revision != "$head" ]]; then
            # The wrapper and external data sources read the checkout's files.
            # NixBot's blobless mirror may lack files unique to this parent.
            # Let Git fetch missing objects from the same public repository.
            failure="Could not check out the parent revision. Retry the command."
            origin=$(git remote get-url origin) || unavailable "$failure"
            git clone -q --no-checkout --local "$checkout" "$runDir/repo" || unavailable "$failure"
            cd "$runDir/repo" || unavailable "$failure"
            git remote set-url origin "$origin" || unavailable "$failure"
            git config remote.origin.promisor true || unavailable "$failure"
            git checkout -q --detach "$revision" || unavailable "$failure"
            git diff --quiet HEAD -- || unavailable "$failure"
          fi
          flake="git+file://$PWD?ref=HEAD&rev=$revision"
          tfConfig="$flake#allSystems.${system}.terranix.terranixConfigurations.nixpedition.result.terraformConfiguration"
          inputs="$runDir/inputs"
          : > "$runDir/diagnostics"
          nix build --no-update-lock-file --out-link "$inputs" \
            "$flake#checks.${system}.terranix-plan-inputs" >/dev/null 2>&1 || failPlan build
          if [[ $NIXBOT_EVENT_KIND == build_finished ]]; then exit 0; fi

          if [[ $revision == "''${revisions[0]}" ]]; then writeAgeKey; fi
          ${config.terranix.prepare}
          ln -s "$config" "$runDir/config.tf.json"
          "$tofu" init -json -input=false -lockfile=readonly \
            > "$runDir/diagnostics" 2>/dev/null || failPlan init
          "$tofu" plan -json -input=false -out="$runDir/plan" \
            > "$runDir/diagnostics" 2>/dev/null || failPlan plan
          "$tofu" show -json "$runDir/plan" > "$runDir/snapshot" 2>/dev/null || failPlan review
        done
      '';
    };
}
