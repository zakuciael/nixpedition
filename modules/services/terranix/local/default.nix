{ inputs, ... }:
{
  services.terranix.nixos =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (import ../_types.nix { inherit lib inputs; }) localModule;
      cfg = config.services.terranix;
    in
    {
      options.services.terranix = localModule pkgs;

      config = {
        # Terranix has already built its apply script when the VM is extended.
        # Point OpenTofu at the local providers so init works without a network.
        virtualisation.vmVariant.systemd.services.terranix.environment.NIX_TERRAFORM_PLUGIN_DIR =
          let
            tofu = cfg.terraformWrapper.package.withPlugins (p: [
              p.hashicorp_local
              p.hashicorp_null
            ]);
          in
          "${tofu}/libexec/terraform-providers";

        systemd.services.terranix = {
          after = [ "network.target" ];
          wantedBy = [ "multi-user.target" ];

          environment = {
            TF_LOG = "debug";
            TF_INPUT = "false"; # Disable user input
          };

          restartTriggers = [ "${cfg.workdir}/config.tf.json" ];

          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe cfg.result.scripts.apply}";
          };
        };
      };
    };
}
