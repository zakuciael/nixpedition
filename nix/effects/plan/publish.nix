{
  hci-effects = { config, pkgs, ... }: {
    terranix.plan.publish = /* bash */ ''
      "$tofu" show -no-color "$runDir/plan" > "$runDir/cli" 2>/dev/null || failPlan review
      ${pkgs.python3}/bin/python -I -B ${./renderer} --head "$head" \
        --stack "$planDir/stack" --cli "$runDir/cli" \
        < "$runDir/snapshot" > "$planDir/summary" 2>/dev/null || failPlan review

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
