{ self, lib, ... }:
{
  flake.hydraJobs.hosts =
    self.nixosConfigurations |> lib.mapAttrs (_: nixos: nixos.config.system.build.toplevel);
}
