{
  # OpenTofu init still requires this plugin while state contains data.external.
  # Remove it after the first successful apply has retired the old secret lookups.
  perSystem.terranix.globalProviders.external = {
    namespace = "hashicorp";
    owner = "opentofu";
    version = "2.4.2";
    hash = "sha256-ZM8MYJJf4HFsVzemj4wN5TKP46MyBOQcGqLQmol9kr0=";
  };
}
