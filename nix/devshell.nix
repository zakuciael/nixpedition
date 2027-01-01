{
  perSystem =
    {
      config,
      pkgs,
      inputs',
      ...
    }:
    {
      devShells = {
        default = pkgs.mkShell {
          name = "nixpedition";

          inputsFrom = [
            config.pre-commit.devShell or { }
            config.clan.devShell or { }
            config.packages.clan-defer-restart
          ];
          packages = with pkgs; [
            statix
            deadnix
            nixfmt
            nixd

            inputs'.nixbot.packages.nixbot-cli
          ];

          CLAN_NO_COMMIT = 1;

          shellHook = ''
            ${config.pre-commit.settings.shellHook}

            echo "Welcome to the \`nixpedition\` direnv shell!"
            echo ""

            echo "Run a disposable VM with nix run .#vm-<machine>."
            echo "Press Ctrl+A, then X to quit. See README.md for port forwarding."
            echo ""
          '';
        };
      };
    };
}
