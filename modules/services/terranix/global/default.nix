{ config, lib, ... }:
{
  perSystem.terranix.terranixConfigurations.nixpedition.modules =
    config.flake.terranixModules |> lib.attrValues;
}
