{
  den,
  # deadnix: skip
  __findFile ? __findFile,
  ...
}:
{
  den.default.nixos =
    {
      host,
      config,
      pkgs,
      lib,
      ...
    }:
    {
      clan.core.vars.generators = {
        "ci-ssh-keys" = {
          share = true;

          files = {
            "authorized-key".secret = false;
            "private-key".secret = true;
            "private-key-json".secret = true;
          };

          runtimeInputs = [
            pkgs.gnused
            pkgs.openssh
          ];

          script = ''
            ssh-keygen -q -t ed25519 -N "" -C "" -f $out/private-key
            # SOPS substitutes these values directly into NixBot's JSON template.
            tr -d '\n' < "$out/private-key.pub" > "$out/authorized-key"
            rm "$out/private-key.pub"
            sed 's/$/\\n/' "$out/private-key" | tr -d '\n' > "$out/private-key-json"
          '';
        };
        "ci-age-key" = {
          share = true;

          files = {
            "public-key".secret = false;
            "private-key".secret = true;
          };

          runtimeInputs = [
            pkgs.age
          ];

          script = ''
            # Only the identity line belongs in the JSON string.
            age-keygen | tail -n 1 | tr -d '\n' > "$out/private-key"
            age-keygen -y "$out/private-key" | tr -d '\n' > "$out/public-key"
          '';
        };
      };

      users.users."root".openssh.authorizedKeys.keyFiles = [
        config.clan.core.vars.generators."ci-ssh-keys".files.authorized-key.path
      ];

      clan.core = {
        sops.defaultGroups = [ "ci" ];
        networking = {
          # buildHost = "localhost";
          targetHost = lib.mkDefault host.hostName;
        };
      };
    };
}
