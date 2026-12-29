{
  # deadnix: skip
  __findFile ? __findFile,
  ...
}:
{
  virtualisation.podman = {
    includes = [
      <virtualisation/podman/user-groups>
    ];

    user-groups =
      { user, ... }:
      {
        nixos.users.users."${user.userName}" = {
          extraGroups = [ "podman" ];
        };
      };

    nixos =
      { pkgs, ... }:
      {
        virtualisation = {
          oci-containers.backend = "podman";
          podman = {
            enable = true;
            dockerCompat = true;
            dockerSocket.enable = true;
            autoPrune = {
              enable = true;
              dates = "weekly";
              flags = [
                "--filter=until=24h"
                "--filter=label!important"
              ];
            };

            # Ensure the default network has DNS enabled
            defaultNetwork.settings.dns_enabled = true;
          };
        };

        environment.systemPackages = with pkgs; [
          # A tool for exploring docker image layers
          dive
          # A tool for displaying status of the containers in the terminal
          podman-tui
        ];
      };
  };
}
