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
      packages.${system} = rec {
        operit2-cli = pkgs.callPackage ./pkgs/cli.nix { };
        operit2-desktop = pkgs.callPackage ./pkgs/desktop.nix { };
        default = operit2-cli;
      };

      # 装了这个之后，NixOS 和 Home Manager 里都能直接写
      # `environment.systemPackages = [ pkgs.operit2-desktop ]`。
      overlays.default = final: _: {
        operit2-cli = final.callPackage ./pkgs/cli.nix { };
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

      # 模块求值检查始终运行；当 pkgs/source.nix 中的归档均配有公开 url 时，
      # 自动一并纳入 operit2-cli 与 operit2-desktop 构建检查。
      checks.${system} =
        nixpkgs.lib.optionalAttrs source.hasRemoteUrl {
          inherit (self.packages.${system}) operit2-cli operit2-desktop;
        }
        // {
          module-eval =
            let
              node =
                (nixpkgs.lib.nixosSystem {
                  inherit system;
                  modules = [
                    self.nixosModules.link
                    {
                      system.stateVersion = "26.05";
                      users.users.operit2 = {
                        isSystemUser = true;
                        group = "operit2";
                        home = "/home/operit2";
                      };
                      services.operit2-link = {
                        enable = true;
                        user = "operit2";
                        bindAddress = "10.0.0.1";
                        firewallInterfaces = [ "tun0" ];
                      };
                    }
                  ];
                }).config.systemd.services.operit2-link;
            in
            pkgs.runCommand "operit2-link-module-check" { } ''
              test '${node.serviceConfig.User}' = operit2
              test '${node.serviceConfig.KillSignal}' = SIGINT
              test '${node.environment.HOME}' = /home/operit2
              grep -q -- '--no-discovery' <<'EOF'
              ${node.serviceConfig.ExecStart}
              EOF
              grep -q -- '--bind 10.0.0.1:37195' <<'EOF'
              ${node.serviceConfig.ExecStart}
              EOF
              touch $out
            '';
        };
    };
}
