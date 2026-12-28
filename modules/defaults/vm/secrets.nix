{ lib, ... }:
{
  den.default.nixos =
    { config, ... }:
    let
      secrets = config.sops.secrets;
      key = "/run/vm-age.key";
      fixtures = "/run/vm-secrets";
    in
    {
      virtualisation.vmVariant =
        { config, pkgs, ... }:
        let
          generators = config.vm.secretGenerators;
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
              mkdir -p ${fixtures}
              recipient=$(age-keygen -y ${key})
              for name in ${secrets |> builtins.attrNames |> lib.escapeShellArgs}; do
                file="${fixtures}/$name"
                [[ ! -s "$file" ]] || continue
                mkdir -p "$(dirname "$file")"
                case "$name" in
                  ${
                    generators
                    |> lib.mapAttrsToList (name: script: "${lib.escapeShellArg name}) ${script} ;;")
                    |> lib.concatLines
                  }
                  *) openssl rand -hex 24 | tr -d '\n' ;;
                esac | sops encrypt --age "$recipient" --filename-override secret \
                  --input-type binary --output-type binary > "$file"
              done
            '';
          };
        in
        {
          options.vm.secretGenerators = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
            description = ''
              Shell commands keyed by SOPS secret name. Each command writes a test
              value to stdout in the guest. Other secrets receive random hex strings.
            '';
          };

          config = {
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
                  name: _: {
                    sopsFile = lib.mkForce "${fixtures}/${name}";
                  }
                );
            };
            system.activationScripts.setupSecrets.text = lib.mkBefore ''
              ${lib.getExe generateSecrets}
            '';
          };
        };
    };
}
