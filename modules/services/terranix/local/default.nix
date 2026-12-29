{ inputs, ... }:
{
  services.terranix = {
    terranix.local = { config, pkgs, ... }: {
      terraformWrapper.prefixText = import ../_provider-lock.nix pkgs config;
      terraformWrapper.package = pkgs.opentofu.withPlugins (p: [
        p.hashicorp_local
        p.hashicorp_null
      ]);
    };

    nixos =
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

        config.systemd.services.terranix = {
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
