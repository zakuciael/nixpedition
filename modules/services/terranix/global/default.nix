{ config, lib, ... }:
let
  modules = config.flake.terranixModules |> lib.attrValues;
in
{
  perSystem =
    { config, pkgs, ... }:
    let
      providers = import ./_providers.nix {
        inherit pkgs;
        email = config.packages.terraform-provider-email;
      };
    in
    {
      terranix.terranixConfigurations.nixpedition = {
        terraformWrapper.package = pkgs.opentofu.withPlugins (_: lib.attrValues providers);
        terraformWrapper.prefixText =
          import ../_provider-lock.nix pkgs
            config.terranix.terranixConfigurations.nixpedition;
        modules = modules ++ [
          {
            terraform.required_providers =
              providers
              |> lib.mapAttrs (
                _: provider: {
                  inherit (provider) version;
                  source = provider.provider-source-address |> lib.removePrefix "registry.opentofu.org/";
                }
              );
          }
        ];
      };
    };
}
