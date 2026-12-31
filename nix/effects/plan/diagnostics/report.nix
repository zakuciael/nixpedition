{
  hci-effects =
    { config, pkgs, ... }:
    let
      python = pkgs.python3.withPackages (p: [
        p.tree-sitter
        p.tree-sitter-json
        p.tree-sitter-grammars.tree-sitter-nix
      ]);
      inherit (pkgs) opentofu;
      # Only public compiler source, never output captured from a PR.
      vocabulary = pkgs.runCommand "terranix-diagnostic-vocabulary.json" { } ''
        ${python}/bin/python ${./catalog.py} ${../renderer} ${opentofu.src}/internal \
          ${opentofu.goModules}/github.com/hashicorp/hcl/v2 > "$out"
      '';
    in
    {
      terranix.plan.report = /* bash */ ''
        failPlan() {
          local stage=$1
          if [[ $NIXBOT_EVENT_KIND == build_finished ]]; then startPlanCheck; fi
          echo "Terranix $stage failed." >&2
          # Provider lock generation runs init during the build. If the wrapper
          # failed to build, recover config errors without a backend, network
          # provider search, module downloads or credentials from the PR.
          if [[ $stage == build ]] && nix build --no-update-lock-file \
              --out-link "$runDir/config.tf.json" "$tfConfig" >/dev/null 2>&1; then
            mkdir "$runDir/empty"
            CHECKPOINT_DISABLE=1 ${pkgs.lib.getExe pkgs.opentofu} -chdir="$runDir" init \
              -json -input=false -backend=false -get=false -plugin-dir="$runDir/empty" \
              > "$runDir/diagnostics" 2>/dev/null || true
          fi

          if [[ -s $runDir/diagnostics && $stage != review ]]; then
            nix eval --no-update-lock-file --json "$tfConfig" --apply 'tf: tf._meta.collectSourceLocations tf.config' \
              > "$runDir/locations" 2>/dev/null || echo '[]' > "$runDir/locations"
          fi

          ${python}/bin/python -B ${./.}/failure.py "$stage" "$revision" "$runDir" ${vocabulary} "$preview" \
            > "$runDir/failure" 2>/dev/null
          checkPullRequest
          if [[ -n $preview ]]; then
            nixbot-pr-comment --replace-marker "terranix-preview-$preview" < "$runDir/failure"
            exit 1
          fi
          # Either the replacement comment (no digest) or the empty artifact
          # invalidates an earlier attempt. Try both even if delivery fails.
          nixbot-pr-comment --replace-marker ${config.terranix.marker} < "$runDir/failure" ||
            echo "Could not publish the Terranix failure comment." >&2
          : > "$runDir/invalid"
          putStateFile "terranix-$pr.age" "$runDir/invalid"
          exit 1
        }
      '';
    };
}
