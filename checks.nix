{
  pkgs,
  self,
  system,
  nixpkgs,
  source,
}:
# Flake 自动化验收：模块求值、运行时冒烟测试与闭包体积预算。
# 升级若超预算，先审计闭包再调整。
let
  mib = 1024 * 1024;
  cliClosureBudgetBytes = 949 * mib;
  desktopClosureBudgetBytes = 2041 * mib;

  cli = self.packages.${system}.operit2-cli;
  desktop = self.packages.${system}.operit2-desktop;

  mkBudgetCheck =
    name: drv: budgetBytes:
    let
      info = pkgs.closureInfo { rootPaths = [ drv ]; };
    in
    pkgs.runCommand name { } ''
      actual=$(cat ${info}/total-nar-size)
      if [ "$actual" -gt ${toString budgetBytes} ]; then
        echo "${name}: 闭包体积 $actual 字节超过预算 ${toString budgetBytes} 字节"
        exit 1
      fi
      touch "$out"
    '';
in
nixpkgs.lib.optionalAttrs source.hasRemoteUrl {
  operit2-cli = cli;
  operit2-desktop = desktop;

  cli-smoke = pkgs.runCommand "operit2-cli-smoke" { } ''
    export HOME="$TMPDIR"
    ${cli}/bin/operit2 --help >/dev/null
    ${cli}/bin/operit2 gateway help >/dev/null
    ${cli}/bin/operit2 cli link --help >/dev/null
    touch "$out"
  '';

  desktop-smoke = pkgs.runCommand "operit2-desktop-smoke" { } ''
    export HOME="$TMPDIR"
    ${desktop}/libexec/operit2-desktop/operit2-cli --help >/dev/null

    test ! -e ${desktop}/libexec/operit2-desktop/.operit2-cli-wrapped
    gst_entries="$(grep -o "^GST_PLUGIN_SYSTEM_PATH_1_0='/nix/store/[^']*" ${desktop}/bin/operit2-desktop)"
    test -n "$gst_entries"
    test -z "$(printf '%s\n' "$gst_entries" | sort | uniq -d)"
    ! grep -q -- '-bin/lib/gstreamer-1.0' ${desktop}/bin/operit2-desktop

    tesseract_dir="$(grep -o '/nix/store/[^:"]*tesseract[^/:"]*' ${desktop}/bin/operit2-desktop | head -1)"
    test -n "$tesseract_dir"
    langs="$("$tesseract_dir/bin/tesseract" --list-langs)"
    for lang in eng chi_sim jpn kor; do
      grep -qx "$lang" <<< "$langs"
    done

    touch "$out"
  '';

  cli-closure-budget = mkBudgetCheck "operit2-cli-closure-budget" cli cliClosureBudgetBytes;
  desktop-closure-budget =
    mkBudgetCheck "operit2-desktop-closure-budget" desktop
      desktopClosureBudgetBytes;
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
}
