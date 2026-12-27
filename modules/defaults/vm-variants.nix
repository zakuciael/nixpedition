{
  den,
  lib,
  self,
  ...
}:
{
  perSystem = { system, ... }: {
    apps =
      (den.hosts.${system} or { })
      |> lib.mapAttrs' (
        name: _:
        lib.nameValuePair "vm-${name}" {
          type = "app";
          program = lib.getExe self.nixosConfigurations.${name}.config.system.build.vm;
          meta.description = "Run ${name} in a disposable QEMU VM";
        }
      );
  };

  den.default.nixos.virtualisation.vmVariant = {
    # Local tests must work without the machine's decryption key.
    sops = {
      secrets = lib.mkForce { };
      templates = lib.mkForce { };
    };
    services.getty.autologinUser = "root";
    virtualisation = {
      graphics = lib.mkDefault false;
      diskImage = null;
      memorySize = lib.mkDefault 4096;
      restrictNetwork = true;
    };
  };
}
