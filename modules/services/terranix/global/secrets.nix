{ inputs, self, ... }:
{
  flake.terranixModules.secrets =
    { config, lib, ... }:
    let
      inherit (lib) mkOption types;
    in
    {
      options.secrets = mkOption {
        default = { };
        type = types.attrsOf (
          types.submodule (
            { name, ... }:
            {
              options = {
                secretName = mkOption {
                  type = types.str;
                  default = lib.replaceStrings [ "_" ] [ "-" ] name;
                };
                ephemeral = mkOption {
                  type = types.bool;
                  default = true;
                  description = "Omit the value from plans and state. Disable only for persistent inputs.";
                };
              };
            }
          )
        );
      };

      config = {
        variable = lib.mapAttrs (_: secret: {
          type = "string";
          sensitive = true;
          inherit (secret) ephemeral;
        }) config.secrets;

        # Only the wrapper needs the mapping from variable names to Clan secrets.
        _meta.secretNames = lib.mapAttrs (_: secret: secret.secretName) config.secrets;
      };
    };

  perSystem =
    {
      config,
      system,
      pkgs,
      lib,
      ...
    }:
    let
      lib' = pkgs.lib.extend (import "${inputs.terranix}/core/helpers.nix" pkgs);
      workdir = "terraform/nixpedition";
      inherit (config.terranix.terranixConfigurations.nixpedition.result.terraformConfiguration._meta)
        secretNames
        ;
      # Resolve Clan's SOPS tools at build time, but read the checkout on every call.
      clanPkgs = inputs.clan-core.inputs.nixpkgs.legacyPackages.${system};
      root = workdir |> lib.path.subpath.components |> lib.concatMapStrings (_: "../");
      clanDir = "${root}${self.clanInternals.inventoryClass.relativeDirectory}" |> lib.removeSuffix "/";
      getSecret = pkgs.writeShellApplication {
        name = "terranix-secret";
        runtimeInputs = [
          clanPkgs.sops
          clanPkgs.gnupg
        ]
        ++ lib.attrVals self.clanInternals.secrets.age.plugins clanPkgs;
        text = ''
          exec sops decrypt ${lib.escapeShellArg clanDir}/sops/secrets/"$1"/secret
        '';
      };
    in
    {
      terranix.terranixConfigurations.nixpedition = {
        inherit workdir;
        terraformWrapper = {
          extraRuntimeInputs = [
            inputs.clan-core.packages.${system}.clan-cli
            getSecret
          ];
          # A saved plan still needs its ephemeral provider inputs at apply time.
          prefixText = ''
            case "''${1-}" in
              plan|apply|destroy|refresh|import|console)
                ${lib.concatMapAttrsStringSep "\n" (name: secret: ''
                  TF_VAR_${name}=$(terranix-secret ${lib.escapeShellArg secret})
                  export TF_VAR_${name}
                '') secretNames}
                ;;
            esac
          '';
        };
        extraArgs = {
          utils = {
            writeSecrets = secrets: {
              provisioner.local-exec =
                secrets
                |> map (
                  {
                    hostName,
                    secret,
                    ref,
                  }:
                  {
                    command = ''
                      echo '${lib'.tf.ref ref}' | clan vars set ${hostName} ${secret}
                    '';
                  }
                );
            };
          };
        };
      };
    };
}
