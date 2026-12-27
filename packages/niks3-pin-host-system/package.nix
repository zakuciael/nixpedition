{
  writeShellApplication,
  stdenv,
  inputs,
}:
writeShellApplication {
  name = "niks3-pin-host-system";
  runtimeInputs = [ inputs.niks3.packages.${stdenv.hostPlatform.system}.default ];
  text = ''
    # PRs carry the base branch name. Tags can also be named like branches.
    if [[ "''${BRANCH_PUSH:-}" != 1 ]]; then
      exit 0
    fi

    : "''${ATTR:?ATTR is required}"
    : "''${BRANCH:?BRANCH is required}"
    : "''${DEFAULT_BRANCH:?DEFAULT_BRANCH is required}"
    : "''${OUT_LINK:?OUT_LINK is required}"
    : "''${PROJECT:?PROJECT is required}"

    hostname=""
    case "$ATTR" in
      hydraJobs.hosts.*)
        hostname="''${ATTR#hydraJobs.hosts.}"
        ;;
      # Fallback while nixbot still evaluates `checks` by default and
      # this flake exposes host tops as checks.<system>.nixos-<hostname>.
      checks.*.nixos-*)
        hostname="''${ATTR##*.nixos-}"
        ;;
      *)
        echo "skip pin: attr=$ATTR"
        exit 0
        ;;
    esac

    if [[ -z "$hostname" || "$hostname" == *"/"* || "$hostname" == *"."* ]]; then
      echo "refusing pin: invalid hostname derived from attr=$ATTR" >&2
      exit 1
    fi

    # Channel selection:
    # - default branch → main
    # - testing-<hostname> → testing (comin test branch convention)
    # - anything else → skip
    channel=""
    if [[ "$BRANCH" == "$DEFAULT_BRANCH" ]]; then
      channel="main"
    elif [[ "$BRANCH" == "testing-$hostname" ]]; then
      channel="testing"
    else
      echo "skip pin: branch=$BRANCH (default=$DEFAULT_BRANCH, testing-$hostname)"
      exit 0
    fi

    # Include the forge project name so multiple repos sharing one niks3
    # cache do not clobber each other's pins. Pin charset: [A-Za-z0-9._-].
    project_name="''${PROJECT//\//.}"
    if [[ ! "$project_name" =~ ^[a-zA-Z0-9._-]+$ ]]; then
      echo "refusing pin: invalid PROJECT=$PROJECT" >&2
      exit 1
    fi

    pin="''${project_name}.''${channel}.''${hostname}"
    echo "pinning $pin → $OUT_LINK"
    exec niks3 push --pin "$pin" "$OUT_LINK"
  '';

  meta = {
    description = "Gate and publish niks3 pins for host system builds";
    mainProgram = "niks3-pin-host-system";
  };
}
