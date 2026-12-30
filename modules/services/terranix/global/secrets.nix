{ inputs, self, ... }:
{
  flake.terranixModules.secrets =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        mkOption
        types
        mkDefault
        ;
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
                };
              };

              config = {
                secretName = mkDefault name;
              };
            }
          )
        );
      };

      config = {
        data.external =
          config.secrets
          |> lib.mapAttrs' (
            name: value: {
              inherit name;
              value = {
                program = [
                  (lib.getExe (
                    pkgs.writeShellApplication {
                      name = "get-${name}-secret";
                      text = ''
                        jq -n --arg secret "$(clan secrets get ${value.secretName})" '{"secret":$secret}'
                      '';
                    }
                  ))
                ];
              };
            }
          );
      };
    };

  perSystem =
    {
      system,
      pkgs,
      lib,
      ...
    }:
    let
      lib' = pkgs.lib.extend (import "${inputs.terranix}/core/helpers.nix" pkgs);
      workdir = "terraform/nixpedition";
      # Both the wrapper and external data sources run in the plan workdir.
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
        terraformWrapper.extraRuntimeInputs = [
          inputs.clan-core.packages.${system}.clan-cli
          getSecret
        ];
        extraArgs = {
          utils = {
            readSecret = name: "\${data.external.${name}.result.secret}";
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
