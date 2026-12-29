{
  perSystem =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkOption types;

      # Use the archives and SHA-256 checksums from the OpenTofu registry. Building
      # Cloudflare from source alone takes over 40 GiB of temporary disk space.
      fetchProvider =
        name: spec:
        let
          inherit (spec)
            version
            hash
            namespace
            owner
            ;
          pname = "terraform-provider-${name}";
          address = "registry.opentofu.org/${namespace}/${name}";
          archive = pkgs.fetchurl {
            url = "https://github.com/${owner}/${pname}/releases/download/v${version}/${pname}_${version}_linux_amd64.zip";
            inherit hash;
          };
        in
        pkgs.runCommand "${pname}-${version}"
          {
            inherit version;
            passthru.provider-source-address = address;
            meta.platforms = [ "x86_64-linux" ];
          }
          ''
            dir="$out/libexec/terraform-providers/${address}/${version}/linux_amd64"
            mkdir -p "$dir"
            ${pkgs.unzip}/bin/unzip -p ${archive} '${pname}*' > "$dir/${pname}_${version}"
            chmod +x "$dir/${pname}_${version}"
          '';

      provider = { name, config, ... }: {
        options = {
          version = mkOption { type = types.str; };
          hash = mkOption { type = types.str; };
          namespace = mkOption {
            type = types.str;
            description = "Provider namespace in the OpenTofu registry.";
            default = name;
          };
          owner = mkOption {
            type = types.str;
            description = "GitHub owner of the release repository.";
            default = config.namespace;
          };
          package = mkOption {
            type = types.package;
            description = "OpenTofu plugin with version and provider-source-address metadata.";
            default = fetchProvider name config;
          };
        };
      };
      inherit (config.terranix) globalProviders;
      plan = config.terranix.terranixConfigurations.nixpedition;
    in
    {
      options.terranix.globalProviders = mkOption {
        type = types.attrsOf (types.submodule provider);
        apply = lib.mapAttrs (_: spec: spec.package);
        description = "OpenTofu providers for the global plan. Set version and hash for a release archive or supply a local package.";
      };

      config.terranix.terranixConfigurations.nixpedition = {
        terraformWrapper = {
          package = pkgs.opentofu.withPlugins (_: lib.attrValues globalProviders);
          prefixText = import ../../_provider-lock.nix pkgs plan;
        };
        modules = [
          {
            terraform.required_providers =
              globalProviders
              |> lib.mapAttrs (
                _: package: {
                  inherit (package) version;
                  source = package.provider-source-address |> lib.removePrefix "registry.opentofu.org/";
                }
              );
          }
        ];
      };
    };
}
