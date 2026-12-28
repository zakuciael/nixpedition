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

  den.default.nixos = { config, ... }: {
    virtualisation.vmVariant =
      { pkgs, ... }:
      let
        secrets = config.sops.secrets;
        key = "/run/vm-age.key";
        fixtures = "/run/vm-secrets";
        generateSecrets = pkgs.writeShellApplication {
          name = "generate-vm-secrets";
          runtimeInputs = with pkgs; [
            age
            coreutils
            openssl
            sops
            config.nix.package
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
                vars/niks3-signing-key/key) nix key generate-secret --key-name vm-cache-1 ;;
                vars/nixbot-access-tokens/nix.conf) echo '# No private inputs in the VM' ;;
                *) openssl rand -hex 24 | tr -d '\n' ;;
              esac | sops encrypt --age "$recipient" --filename-override secret \
                --input-type binary --output-type binary > "$file"
            done
          '';
        };
      in
      {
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
  };
}
