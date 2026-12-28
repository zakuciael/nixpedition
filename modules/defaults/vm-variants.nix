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
            pkgs.writeShellScript "vm-${name}" ''
              exec ${lib.getExe pkgs.python3} ${./run-vm.py} ${lib.getExe vm} ${lib.escapeShellArg name} "$@"
            ''
            |> toString;
          meta.description = "Run ${name} in a disposable QEMU VM";
        }
      );
  };

  den.default.nixos.virtualisation.vmVariant = { pkgs, ... }: {
    # Local tests must work without the machine's decryption key.
    sops = {
      secrets = lib.mkForce { };
      templates = lib.mkForce { };
    };

    services.getty.autologinUser = "root";
    virtualisation = {
      graphics = lib.mkDefault false;
      diskSize = lib.mkDefault (50 * 1024);
      writableStoreUseTmpfs = false;
      memorySize = lib.mkDefault 4096;
      restrictNetwork = true;
    };

    # Only the runner's 9p exports have the vm- prefix.
    systemd.services.vm-shares = {
      wantedBy = [ "multi-user.target" ];
      before = [ "getty.target" ];
      serviceConfig.Type = "oneshot";
      path = [ pkgs.util-linux ];
      script = ''
        shopt -s nullglob
        for file in /sys/bus/virtio/drivers/9pnet_virtio/*/mount_tag; do
          IFS= read -r -d "" tag < "$file"
          [[ $tag == vm-* ]] || continue
          mount -t 9p -o trans=virtio,version=9p2000.L,nodev,nosuid --mkdir "$tag" "/mnt/''${tag#vm-}"
        done
      '';
    };
  };
}
