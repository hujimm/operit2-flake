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
  cliHeadlessClosureBudgetBytes = 469 * mib;
  desktopClosureBudgetBytes = 2041 * mib;
  relayClosureBudgetBytes = 5 * mib;

  sysPkgs = self.packages.${system};
  hasCli = sysPkgs ? operit2-cli;
  hasDesktop = sysPkgs ? operit2-desktop;
  hasRelay = sysPkgs ? operit2-relay;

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
nixpkgs.lib.optionalAttrs (source.hasRemoteUrl && hasCli) {
  inherit (sysPkgs) operit2-cli operit2-cli-headless;

  cli-smoke = pkgs.runCommand "operit2-cli-smoke" { } ''
    export HOME="$TMPDIR"
    ${sysPkgs.operit2-cli}/bin/operit2 --help >/dev/null
    ${sysPkgs.operit2-cli}/bin/operit2 gateway help >/dev/null
    ${sysPkgs.operit2-cli}/bin/operit2 cli link --help >/dev/null
    touch "$out"
  '';

  cli-headless-smoke =
    let
      info = pkgs.closureInfo { rootPaths = [ sysPkgs.operit2-cli-headless ]; };
    in
    pkgs.runCommand "operit2-cli-headless-smoke" { } ''
      export HOME="$TMPDIR"
      ${sysPkgs.operit2-cli-headless}/bin/operit2 --help >/dev/null
      ${sysPkgs.operit2-cli-headless}/bin/operit2 gateway help >/dev/null
      ${sysPkgs.operit2-cli-headless}/bin/operit2 cli link --help >/dev/null
      ! grep -qE '^/nix/store/[a-z0-9]{32}-(python3|nodejs)' ${info}/store-paths
      touch "$out"
    '';

  cli-closure-budget =
    mkBudgetCheck "operit2-cli-closure-budget" sysPkgs.operit2-cli
      cliClosureBudgetBytes;
  cli-headless-closure-budget =
    mkBudgetCheck "operit2-cli-headless-closure-budget" sysPkgs.operit2-cli-headless
      cliHeadlessClosureBudgetBytes;
}
// nixpkgs.lib.optionalAttrs (source.hasRemoteUrl && hasDesktop) {
  inherit (sysPkgs) operit2-desktop;

  desktop-smoke = pkgs.runCommand "operit2-desktop-smoke" { } ''
    export HOME="$TMPDIR"
    ${sysPkgs.operit2-desktop}/libexec/operit2-desktop/operit2-cli --help >/dev/null
    ${sysPkgs.operit2-desktop}/bin/operit2-desktop-cli --help >/dev/null

    test ! -e ${sysPkgs.operit2-desktop}/libexec/operit2-desktop/.operit2-cli-wrapped
    test ! -e ${sysPkgs.operit2-desktop}/libexec/operit2-desktop/lib/fvp-codecs
    nested_sos="$(find ${sysPkgs.operit2-desktop}/libexec/operit2-desktop/lib -mindepth 2 -name '*.so*')"
    test -z "$nested_sos"

    app_dir="${sysPkgs.operit2-desktop}/libexec/operit2-desktop"
    for elf in "$app_dir/operit2" "$app_dir/operit-core" "$app_dir/operit2-cli" "$app_dir"/lib/*.so*; do
      [ -f "$elf" ] && [ ! -L "$elf" ] || continue
      rpath="$(${pkgs.patchelf}/bin/patchelf --print-rpath "$elf")"
      IFS=':' read -ra entries <<< "$rpath"
      for entry in "''${entries[@]}"; do
        case "$entry" in
          "${sysPkgs.operit2-desktop}"/*)
            if [ "$entry" != "$app_dir/lib" ]; then
              echo "RPATH pollution in $elf: $entry" >&2
              exit 1
            fi
            ;;
        esac
      done
    done
    gst_entries="$(grep -o "^GST_PLUGIN_SYSTEM_PATH_1_0='/nix/store/[^']*" ${sysPkgs.operit2-desktop}/bin/operit2-desktop)"
    test -n "$gst_entries"
    test -z "$(printf '%s\n' "$gst_entries" | sort | uniq -d)"
    ! grep -q -- '-bin/lib/gstreamer-1.0' ${sysPkgs.operit2-desktop}/bin/operit2-desktop

    tesseract_dir="$(grep -o '/nix/store/[^:"]*tesseract[^/:"]*' ${sysPkgs.operit2-desktop}/bin/operit2-desktop | head -1)"
    test -n "$tesseract_dir"
    langs="$("$tesseract_dir/bin/tesseract" --list-langs)"
    for lang in eng chi_sim jpn kor; do
      grep -qx "$lang" <<< "$langs"
    done

    screenshot_dir="$(grep -o '/nix/store/[^:"]*gnome-screenshot[^/:"]*' ${sysPkgs.operit2-desktop}/bin/operit2-desktop | head -1)"
    test -n "$screenshot_dir"
    set +e
    screenshot_out="$("$screenshot_dir/bin/gnome-screenshot" 2>&1)"
    screenshot_status=$?
    set -e
    test "$screenshot_status" -ne 0
    grep -q 'missing -f/--file' <<< "$screenshot_out"

    touch "$out"
  '';

  desktop-closure-budget =
    mkBudgetCheck "operit2-desktop-closure-budget" sysPkgs.operit2-desktop
      desktopClosureBudgetBytes;
}
// nixpkgs.lib.optionalAttrs (source.hasRemoteUrl && hasRelay) {
  inherit (sysPkgs) operit2-relay;

  relay-smoke = pkgs.runCommand "operit2-relay-smoke" { } ''
    set +e
    output="$(env -i ${sysPkgs.operit2-relay}/bin/operit-relay 2>&1)"
    status=$?
    set -e
    test "$status" -ne 0
    grep -q 'OPERIT_RELAY_TOKEN' <<< "$output"
    touch "$out"
  '';

  relay-closure-budget =
    mkBudgetCheck "operit2-relay-closure-budget" sysPkgs.operit2-relay
      relayClosureBudgetBytes;
}
// nixpkgs.lib.optionalAttrs hasRelay {
  relay-module-eval =
    let
      evalRelay =
        extraCfg:
        (nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            self.nixosModules.relay
            {
              system.stateVersion = "26.05";
              services.operit2-relay = {
                enable = true;
                environmentFile = "/etc/operit-relay.env";
                openFirewall = true;
              }
              // extraCfg;
            }
          ];
        }).config;

      directCfg = evalRelay { };
      proxyCfg = evalRelay {
        bindAddress = "127.0.0.1";
        stunBindAddress = "0.0.0.0";
        stunUrls = [ "stun:relay.example.com:37197" ];
      };
      directUnit = directCfg.systemd.services.operit2-relay;
      proxyUnit = proxyCfg.systemd.services.operit2-relay;
    in
    assert directUnit.serviceConfig.DynamicUser;
    assert directUnit.serviceConfig.KillSignal == "SIGINT";
    assert directUnit.serviceConfig.EnvironmentFile == "/etc/operit-relay.env";
    assert builtins.elem 37197 directCfg.networking.firewall.allowedTCPPorts;
    assert builtins.elem 37197 directCfg.networking.firewall.allowedUDPPorts;
    assert !(builtins.elem 37197 proxyCfg.networking.firewall.allowedTCPPorts);
    assert builtins.elem 37197 proxyCfg.networking.firewall.allowedUDPPorts;
    pkgs.runCommand "operit2-relay-module-check" { } ''
      test '${directUnit.environment.OPERIT_RELAY_BIND}' = '0.0.0.0:37197'
      test '${directUnit.environment.OPERIT_RELAY_STUN_BIND}' = '0.0.0.0:37197'
      test '${proxyUnit.environment.OPERIT_RELAY_BIND}' = '127.0.0.1:37197'
      test '${proxyUnit.environment.OPERIT_RELAY_STUN_BIND}' = '0.0.0.0:37197'
      test '${proxyUnit.environment.OPERIT_RELAY_STUN_URLS}' = 'stun:relay.example.com:37197'
      touch $out
    '';
}
// nixpkgs.lib.optionalAttrs hasCli {
  module-eval =
    let
      evalNode =
        strictSandbox:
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
                inherit strictSandbox;
              };
            }
          ];
        }).config.systemd.services.operit2-link;

      node = evalNode false;
      sandboxNode = evalNode true;
    in
    assert !(node.serviceConfig ? NoNewPrivileges);
    assert sandboxNode.serviceConfig.NoNewPrivileges;
    assert sandboxNode.serviceConfig.ProtectSystem == "strict";
    assert builtins.elem "/tmp" sandboxNode.serviceConfig.ReadWritePaths;
    assert !(sandboxNode.serviceConfig ? PrivateTmp);
    pkgs.runCommand "operit2-link-module-check" { } ''
      test '${node.serviceConfig.User}' = operit2
      test '${node.serviceConfig.KillSignal}' = SIGTERM
      test '${toString node.serviceConfig.TimeoutStopSec}' = 20
      test '${node.environment.HOME}' = /home/operit2
      test '${node.environment.OPERIT_CLI_SECRET_STORE}' = file
      grep -q -- 'dbus-run-session' <<'EOF'
      ${node.serviceConfig.ExecStart}
      EOF
      grep -q -- '--no-discovery' <<'EOF'
      ${node.serviceConfig.ExecStart}
      EOF
      grep -q -- '--bind 10.0.0.1:37195' <<'EOF'
      ${node.serviceConfig.ExecStart}
      EOF
      touch $out
    '';
}
