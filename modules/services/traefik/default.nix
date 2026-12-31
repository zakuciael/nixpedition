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
        mkDefault
        optionalAttrs
        mapAttrs'
        foldl
        recursiveUpdate
        ;

      dynamicDir = "/var/lib/traefik/dynamic";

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

          # Reserve this directory for generated routes. D removes unmanaged
          # entries but preserves the L+ links so Traefik keeps serving them.
          "${dynamicDir}".D = {
            inherit (cfg) group;
            user = "traefik";
            mode = "0700";
          };
        }
        // (
          cfg.dynamicFiles
          |> mapAttrs' (
            name: value: {
              name = "${dynamicDir}/_nixos-${name}.yml";
              value = {
                "L+" = {
                  mode = "0444";
                  argument = toString (format.generate name value);
                };
              };
            }
          )
        );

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
