{
  hci-effects = { config, pkgs, ... }: {
    terranix.plan.publish = /* bash */ ''
      if [[ $preview == current ]]; then
        comparison=(--previous "$parent" --parent "$planDir/$parentHead/snapshot")
      else
        "$tofu" show -no-color "$runDir/plan" > "$runDir/cli" 2>/dev/null || failPlan review
        comparison=(--cli "$runDir/cli")
      fi

      ${pkgs.python3}/bin/python -I -B ${./renderer} --head "$head" \
        --pr "$pr" --preview "$preview" --stack "$planDir/stack" "''${comparison[@]}" \
        < "$runDir/snapshot" > "$planDir/summary" 2>"$runDir/diagnostics" || failPlan review

      if [[ -n $preview ]]; then
        checkPullRequest
        nixbot-pr-comment --replace-marker "terranix-preview-$preview" < "$planDir/summary"
        exit 0
      fi

      ${config.terranix.runtime}
      echo "$base" > "$planDir/base"
      tar -C "$planDir" -czf - runtime base stack trees -C "$runDir" plan |
        age -r "$(readSecretString age .publicKey)" -o "$planDir/plan.age"
      proof=$(digest "$pr" "$planDir")
      checkPullRequest
      stat -c 'Encrypted Terranix plan is %s bytes' "$planDir/plan.age"
      putStateFile "terranix-$pr.age" "$planDir/plan.age"
      {
        cat "$planDir/summary"
        printf '<!-- terranix-sha256:%s -->' "$proof"
      } | nixbot-pr-comment --replace-marker ${config.terranix.marker}
    '';
  };
}
