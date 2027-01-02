{
  perSystem.terranix.globalProviders.ovh = {
    version = "2.22.0";
    hash = "sha256-GJ3CwS/zB1PEPoD3NXpshUY7NQ1nwDViGKgthpQArj8=";
  };

  flake.terranixModules.ovh =
    { lib, ... }:
    {
      secrets = {
        ovh_client_id = { };
        ovh_client_secret = { };
        # The OVH data source persists service_name and rejects ephemeral inputs.
        ovh_francois_service_name.ephemeral = false;
      };

      provider."ovh" = {
        endpoint = "ovh-eu";
        client_id = lib.tf.ref "var.ovh_client_id";
        client_secret = lib.tf.ref "var.ovh_client_secret";
      };

      data."ovh_vps"."francois".service_name = lib.tf.ref "var.ovh_francois_service_name";

      locals."machine-francois-ipv4" =
        lib.tf.ref "[for cidr in data.ovh_vps.francois.ips : cidr if ! can(regex(\"::\", cidr))][0]";
    };
}
