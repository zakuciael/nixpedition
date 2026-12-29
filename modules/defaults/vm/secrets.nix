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
          executionOrder =
            generators:
            generators
            |> builtins.attrNames
            |> lib.concatMap withDependencies
            |> lib.unique;
          required = executionOrder selected;

          # Only user secrets and their dependencies can run before account creation.
          # Service generators such as ssh-keygen need a working user database.
          early =
            selected
            |> lib.filterAttrs (
              _: gen:
              gen.files |> builtins.attrValues |> builtins.any (file: file.deploy && file.neededFor == "users")
            )
            |> executionOrder;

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
          # Clearing a persisted prompt can remove its implicit output in the VM.
          # Keep the host's SOPS settings only for files the guest still installs.
          secrets =
            generated
            // (
              hostSecrets
              |> lib.filterAttrs (name: _: !lib.hasPrefix "vars/" name || builtins.hasAttr name generated)
              |> lib.mapAttrs (_: _: { })
            );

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
              ${pkgs.runtimeShell} ${gen.finalScript}
            '';

          phaseFor = name: if config.sops.secrets.${name}.neededForUsers then "users" else "services";
          filesFor = phase: secrets |> builtins.attrNames |> lib.filter (name: phaseFor name == phase);

          generateSecrets =
            phase: names:
            pkgs.writeShellApplication {
              name = "generate-vm-${phase}-secrets";
              runtimeInputs = with pkgs; [
                age
                coreutils
                openssl
                sops
              ];
              text = ''
                umask 077
                [[ ! -d ${fixtures}/${phase} ]] || exit 0
                work=/run/vm-vars
                mkdir -p ${fixtures} "$work/encrypted"
                trap 'rm -rf "$work"' EXIT

                ${names |> lib.concatMapStringsSep "\n" runGenerator}

                recipient=$(age-keygen -y ${key})
                files=(${filesFor phase |> lib.escapeShellArgs})
                for name in "''${files[@]}"; do
                  file="$work/encrypted/$name"
                  mkdir -p "$(dirname "$file")"
                  # Standalone Clan secrets have no generator.
                  if [[ $name == vars/* ]]; then
                    cat "$work/$name"
                  else
                    openssl rand -hex 24 | tr -d '\n'
                  fi | sops encrypt --age "$recipient" --filename-override secret \
                    --input-type binary --output-type binary > "$file"
                done
                mv "$work/encrypted" ${fixtures}/${phase}
                # A service may depend on the exact value generated for a user.
                ${lib.optionalString (phase == "users" && filesFor "services" != [ ]) "trap - EXIT"}
              '';
            };
        in
        {
          assertions =
            required
            |> map (name: {
              assertion = generators.${name}.prompts == { };
              message = ''
                Clan generator '${name}' requires interactive input. Override
                virtualisation.vmVariant.clan.core.vars.generators.${name} with
                prompts = lib.mkForce { }; and a script that writes the VM outputs.
              '';
            });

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
                  sopsFile = lib.mkForce "${fixtures}/${phaseFor name}/${name}";
                }
              );
          };
          system.activationScripts = {
            setupSecretsForUsers = lib.mkIf (filesFor "users" != [ ]) {
              text = lib.mkBefore (lib.getExe (generateSecrets "users" early));
            };
            setupSecrets = lib.mkIf (filesFor "services" != [ ]) {
              text = lib.mkBefore (lib.getExe (generateSecrets "services" (lib.subtractLists early required)));
            };
          };
        };
    };
}
