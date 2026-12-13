{
  description = "Operit2 的 Nix 打包：桌面 GUI、CLI/TUI、独立传输中继及可选 NixOS 模块（x86_64-linux）";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      source = pkgs.callPackage ./pkgs/source.nix { };
    in
    {
      packages.${system} =
        let
          p = self.overlays.default pkgs pkgs;
        in
        {
          inherit (p)
            operit2-cli
            operit2-cli-headless
            operit2-desktop
            operit2-relay
            ;
          default = p.operit2-cli;
        };

      # 装了这个之后，NixOS 和 Home Manager 里都能直接写
      # `environment.systemPackages = [ pkgs.operit2-desktop ]`。
      overlays.default = final: _: {
        operit2-cli = final.callPackage ./pkgs/cli.nix { };
        operit2-cli-headless = final.callPackage ./pkgs/cli.nix { withScriptingRuntimes = false; };
        operit2-desktop = final.callPackage ./pkgs/desktop.nix { };
        operit2-relay = final.callPackage ./pkgs/relay.nix { };
      };

      # 两个正交的服务端模块：link 跑有状态 CoreNode（Space 成员）；relay 跑无状态传输中继与 STUN。
      nixosModules = {
        link = import ./modules/nixos-link.nix;
        relay = import ./modules/nixos-relay.nix;
        default = self.nixosModules.link;
      };

      formatter.${system} = pkgs.nixfmt;

      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          nixd
          nixfmt
          statix
          deadnix
        ];
      };

      apps.${system}.update = {
        type = "app";
        program = nixpkgs.lib.getExe (
          pkgs.writeShellApplication {
            name = "operit2-update";
            runtimeInputs = with pkgs; [
              python3
              gh
              git
            ];
            text = ''
              for arg in "$@"; do
                case "$arg" in
                  -h | --help) exec python3 ${./pkgs/update.py} "$@" ;;
                esac
              done

              python3 ${./pkgs/update.py} "$@"
              nix build .#operit2-cli .#operit2-cli-headless .#operit2-desktop .#operit2-relay --no-link -L
              nix flake check -L
              git diff --stat
              echo "确认无误后 git commit && git push"
            '';
          }
        );
      };

      checks.${system} = import ./checks.nix {
        inherit
          pkgs
          self
          system
          nixpkgs
          source
          ;
      };
    };
}
