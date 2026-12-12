{
  description = "Operit2 的 Nix 打包：桌面 GUI、CLI/TUI，以及可选的 Link 常驻节点模块（x86_64-linux）";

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
          inherit (p) operit2-cli operit2-cli-headless operit2-desktop;
          default = p.operit2-cli;
        };

      # 装了这个之后，NixOS 和 Home Manager 里都能直接写
      # `environment.systemPackages = [ pkgs.operit2-desktop ]`。
      overlays.default = final: _: {
        operit2-cli = final.callPackage ./pkgs/cli.nix { };
        operit2-cli-headless = final.callPackage ./pkgs/cli.nix { withScriptingRuntimes = false; };
        operit2-desktop = final.callPackage ./pkgs/desktop.nix { };
      };

      # 唯一的模块：systemd 服务 + 用户 HOME + 防火墙。配对与 Space 属于运行时。
      nixosModules = {
        link = import ./modules/nixos-link.nix;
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
              nix build .#operit2-cli .#operit2-desktop --no-link -L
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
