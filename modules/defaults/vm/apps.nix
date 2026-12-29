{
  den,
  lib,
  self,
  ...
}:
{
  perSystem = { pkgs, system, ... }: {
    apps =
      (den.hosts.${system} or { })
      |> lib.mapAttrs' (
        name: _:
        let
          vm = self.nixosConfigurations.${name}.config.system.build.vm;
        in
        lib.nameValuePair "vm-${name}" {
          type = "app";
          program =
            pkgs.writers.writePython3Bin "vm-${name}" {
              makeWrapperArgs = [
                "--add-flag"
                (lib.getExe vm)
                "--add-flag"
                name
              ];
            } ./run-vm.py
            |> lib.getExe;
          meta.description = "Run ${name} in a disposable QEMU VM";
        }
      );
  };
}
