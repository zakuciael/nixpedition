{
  den.quirks.traefik = {
    description = "Traefik dynamic file declarations";
  };

  services.traefik.nixos =
    {
      traefik,
      config,
      pkgs,
      lib,
      ...
    }:
    let
      inherit (lib)
        concatMapStringsSep
        escapeShellArg
        mkDefault
        optionalAttrs
        mapAttrs'
        foldl
        recursiveUpdate
        ;

      dynamicDir = "/var/lib/traefik/dynamic";
      linkName = name: "_nixos-${name}.yml";

      format = pkgs.formats.json { };
      cfg = config.services.traefik;
    in
    {
      options.services.traefik.dynamicFiles = lib.mkOption {
        internal = true;
        type = lib.types.attrsOf lib.types.json;
        description = "Merged Traefik service declarations keyed by dynamic configuration file name.";
      };

      config = {
        networking.firewall.allowedTCPPorts = [ 80 ];

        services.traefik = {
          enable = true;
          dynamicFiles = traefik |> foldl recursiveUpdate { };

          # Set the group to the currently enabled OCI Containers backend, so that the Docker/Podman integration works.
          group = config.virtualisation.oci-containers.backend;

          staticConfigOptions = {
            entryPoints.http = {
              address = ":80";
              asDefault = true;
            };

            # Enable docker provider only if a OCI Container backend is enabled and it exposes an API socket.
            providers = {
              file = {
                directory = dynamicDir;
                watch = true;
              };
            }
            // (optionalAttrs
              (
                (
                  config.virtualisation.oci-containers.backend == "podman"
                  && config.virtualisation.podman.dockerSocket.enable
                )
                || config.virtualisation.oci-containers.backend == "docker"
              )
              {
                docker = {
                  endpoint = "unix:///var/run/docker.sock";
                  watch = true;
                  exposedByDefault = false;
                };
              }
            );

            global = {
              checkNewVersion = false;
              sendAnonymousUsage = false;
            };

            log = {
              level = mkDefault "INFO";
              format = "common";
            };
            accessLog.format = "common";
          };
        };

        systemd.tmpfiles.settings."traefik" = {
          "${cfg.dataDir}".d = {
            inherit (cfg) group;
            user = "traefik";
            mode = "0700";
          };

          "${dynamicDir}".d = {
            inherit (cfg) group;
            user = "traefik";
            mode = "0700";
          };
        }
        // (
          cfg.dynamicFiles
          |> mapAttrs' (
            name: value: {
              name = "${dynamicDir}/${linkName name}";
              value = {
                "L+" = {
                  mode = "0444";
                  argument = toString (format.generate name value);
                };
              };
            }
          )
        );

        # Traefik can reload an empty directory between tmpfiles removal and
        # creation. Leave current links in place for L+ to update atomically.
        system.activationScripts.pruneTraefikLinks.text =
          let
            escapeGlob = lib.escape (lib.stringToCharacters "\\*?[");
            keepLinks =
              cfg.dynamicFiles
              |> builtins.attrNames
              |> concatMapStringsSep " " (name: "! -name ${linkName name |> escapeGlob |> escapeShellArg}");
          in
          ''
            if [[ -d ${dynamicDir} ]]; then
              find ${dynamicDir} -maxdepth 1 -type l -name '${linkName "*"}' ${keepLinks} -delete
            fi
          '';

        # Custom traefik config when running inside a VM
        virtualisation.vmVariant = {
          networking.firewall.allowedTCPPorts = [ 8080 ];

          services.traefik.staticConfigOptions = {
            api.insecure = true;
            log.level = "TRACE";
          };
        };
      };
    };
}
