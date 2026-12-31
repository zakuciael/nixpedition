{
  hci-effects =
    { config, system, ... }:
    {
      terranix.plan.generate = /* bash */ ''
        revision=$head
        runDir="$planDir/$revision"
        mkdir "$runDir"
        flake="git+file://$PWD?ref=HEAD&rev=$revision"
        inputs="$runDir/inputs"
        : > "$runDir/diagnostics"
        nix build --no-update-lock-file --out-link "$inputs" \
          "$flake#checks.${system}.terranix-plan-inputs" >/dev/null 2>&1 || failPlan build

        writeAgeKey
        ${config.terranix.prepare}
        "$tofu" init -json -input=false -lockfile=readonly \
          > "$runDir/diagnostics" 2>/dev/null || failPlan init
        "$tofu" plan -json -input=false -out="$runDir/plan" \
          > "$runDir/diagnostics" 2>/dev/null || failPlan plan
        "$tofu" show -json "$runDir/plan" > "$runDir/snapshot" 2>/dev/null || failPlan review
      '';
    };
}
