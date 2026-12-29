{ pkgs, email }:
let
  # Use the archives and SHA-256 checksums from the OpenTofu registry. Building
  # Cloudflare from source alone takes over 40 GiB of temporary disk space.
  provider =
    {
      name,
      version,
      hash,
      namespace ? name,
      owner ? namespace,
    }:
    let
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
in
{
  inherit email;

  cloudflare = provider {
    name = "cloudflare";
    version = "5.25.0";
    hash = "sha256-bkovbtEFtTU8e1aWLQD5I4c91or2UJubn1lQV+26GRU=";
  };
  external = provider {
    name = "external";
    namespace = "hashicorp";
    owner = "opentofu";
    version = "2.4.2";
    hash = "sha256-ZM8MYJJf4HFsVzemj4wN5TKP46MyBOQcGqLQmol9kr0=";
  };
  ovh = provider {
    name = "ovh";
    version = "2.22.0";
    hash = "sha256-GJ3CwS/zB1PEPoD3NXpshUY7NQ1nwDViGKgthpQArj8=";
  };
}
