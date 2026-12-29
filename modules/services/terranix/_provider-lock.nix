# A Nix rebuild can change the provider checksum without changing its version.
# Resolve the lock from the bundled providers so init also replaces stale plugins.
pkgs: plan:
let
  lock = pkgs.runCommand "terranix-provider-lock" { } ''
    ln -s ${plan.result.terraformConfiguration} config.tf.json
    ${pkgs.lib.getExe plan.terraformWrapper.package} init -backend=false -input=false
    mv .terraform.lock.hcl "$out"
  '';
in
''
  if [[ ''${1-} == init ]]; then
    ln -sfn ${lock} .terraform.lock.hcl
  fi
''
