{
  description = "Operit2 的 Nix 打包：桌面 GUI、CLI/TUI（x86_64/aarch64-linux）、独立传输中继及可选 NixOS 模块";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      # 清单本身与架构无关，直接读取纯 JSON 以动态决定各架构导出的包与支持的系统列表。
      sourceData = builtins.fromJSON (builtins.readFile ./pkgs/sources.json);
      systems = nixpkgs.lib.unique (
        nixpkgs.lib.concatMap builtins.attrNames (builtins.attrValues sourceData.assets)
      );
      forAllSystems = nixpkgs.lib.genAttrs systems;
      hasAsset = kind: system: builtins.hasAttr system (sourceData.assets.${kind} or { });
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          p = self.overlays.default pkgs pkgs;
        in
        nixpkgs.lib.optionalAttrs (hasAsset "cli" system) {
          inherit (p) operit2-cli operit2-cli-headless;
          default = p.operit2-cli;
        }
        // nixpkgs.lib.optionalAttrs (hasAsset "app" system) {
          inherit (p) operit2-desktop;
        }
        // nixpkgs.lib.optionalAttrs (hasAsset "relay" system) {
          inherit (p) operit2-relay;
        }
      );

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

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);

      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              nixd
              nixfmt
              statix
              deadnix
            ];
          };
        }
      );

      apps = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          update = {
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
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          source = pkgs.callPackage ./pkgs/source.nix { };
        in
        import ./checks.nix {
          inherit
            pkgs
            self
            system
            nixpkgs
            source
            ;
        }
      );
    };
}
