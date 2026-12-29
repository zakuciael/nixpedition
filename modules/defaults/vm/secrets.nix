{ lib, ... }:
{
  den.default.nixos =
    { config, ... }:
    let
      hostSecrets = config.sops.secrets;
      key = "/run/vm-age.key";
      fixtures = "/run/vm-secrets";
    in
    {
      virtualisation.vmVariant =
        { config, pkgs, ... }:
        let
          inherit (config.clan.core.vars) generators;
          inherit (lib) escapeShellArg;

          # Preserve public configuration such as hostnames and ports. Generate
          # deployed secrets and their dependencies once each, in dependency order.
          deployed =
            file:
            file.deploy
            && builtins.elem file.neededFor [
              "users"
              "services"
            ];
          selected =
            generators
            |> lib.filterAttrs (
              _: gen: gen.files |> builtins.attrValues |> builtins.any (file: file.secret && deployed file)
            );
          withDependencies =
            name: (generators.${name}.dependencies |> lib.concatMap withDependencies) ++ [ name ];
          required =
            selected
            |> builtins.attrNames
            |> lib.concatMap withDependencies
            |> lib.unique;

          # Clan registers only secrets already present in the repository. Include
          # new VM outputs and matching public keys for runtime templates as well.
          generated =
            selected
            |> lib.concatMapAttrs (
              name: gen:
              gen.files
              |> lib.filterAttrs (_: deployed)
              |> lib.mapAttrs' (
                file: spec:
                lib.nameValuePair "vars/${name}/${file}" {
                  inherit (spec)
                    owner
                    group
                    mode
                    restartUnits
                    ;
                  neededForUsers = spec.neededFor == "users";
                  format = "binary";
                }
              )
            );
          secrets = generated // (hostSecrets |> lib.mapAttrs (_: _: { }));

          runGenerator =
            name:
            let
              gen = generators.${name};
            in
            ''
              name=${escapeShellArg name}
              export in="$work/inputs/$name" out="$work/vars/$name" prompts="$work/prompts/$name"
              mkdir -p "$in" "$out" "$prompts"
              ${
                gen.dependencies
                |> lib.concatMapStringsSep "\n" (dep: ''ln -s "$work/vars/"${escapeShellArg dep} "$in/"'')
              }
              ${
                gen.prompts
                |> builtins.attrNames
                |> lib.concatMapStringsSep "\n" (prompt: ''random_value > "$prompts/"${escapeShellArg prompt}'')
              }
              ${pkgs.runtimeShell} ${gen.finalScript}
            '';

          generateSecrets = pkgs.writeShellApplication {
            name = "generate-vm-secrets";
            runtimeInputs = with pkgs; [
              age
              coreutils
              openssl
              sops
            ];
            text = ''
              umask 077
              [[ ! -d ${fixtures} ]] || exit 0
              work=$(mktemp -d /run/vm-vars.XXXXXXXX)
              trap 'rm -rf "$work"' EXIT
              random_value() { openssl rand -hex 24 | tr -d '\n'; }

              ${required |> lib.concatMapStringsSep "\n" runGenerator}

              mkdir -p "$work/encrypted"
              recipient=$(age-keygen -y ${key})
              for name in ${secrets |> builtins.attrNames |> lib.escapeShellArgs}; do
                file="$work/encrypted/$name"
                mkdir -p "$(dirname "$file")"
                # Standalone Clan secrets have no generator.
                if [[ $name == vars/* ]]; then
                  cat "$work/$name"
                else
                  random_value
                fi | sops encrypt --age "$recipient" --filename-override secret \
                  --input-type binary --output-type binary > "$file"
              done
              mv "$work/encrypted" ${fixtures}
            '';
          };
        in
        {
          # Keep Clan's file permissions and templates. Only the guest has the
          # throwaway age key and encrypted inputs, so build-time validation is off.
          sops = {
            age = {
              keyFile = lib.mkForce key;
              generateKey = true;
            };
            validateSopsFiles = false;
            secrets =
              secrets
              |> lib.mapAttrs (
                name: attrs:
                attrs
                // {
                  sopsFile = lib.mkForce "${fixtures}/${name}";
                }
              );
          };
          system.activationScripts.setupSecrets.text = lib.mkBefore ''
            ${lib.getExe generateSecrets}
          '';
        };
    };
}
