{ lib, ... }:
{
  den.default.nixos.virtualisation.vmVariant = { pkgs, ... }: {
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
