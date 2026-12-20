# Operit2 独立无状态传输层中继与 STUN/ICE 协调服务。
#
# 与 services.operit2-link 的区别：
#   * operit2-link 运行完整的 CoreNode，有节点身份、加入 Space 并持续同步聊天与文件副本；
#   * operit2-relay 是无状态中继/STUN 服务，不加入 Space 也不保存任何业务数据，
#     供无法直连（无公网 IP 或未安装 EasyTier）的客户端做公网打洞与 WebSocket 字节转发。
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.operit2-relay;
  effectiveStunBind = if cfg.stunBindAddress != null then cfg.stunBindAddress else cfg.bindAddress;
  effectiveStunPort = if cfg.stunPort != null then cfg.stunPort else cfg.port;

  formatEndpoint =
    addr: port:
    if lib.hasInfix ":" addr then "[${addr}]:${toString port}" else "${addr}:${toString port}";
  isLoopback =
    addr:
    builtins.elem addr [
      "127.0.0.1"
      "::1"
      "localhost"
    ];
in
{
  options.services.operit2-relay = {
    enable = lib.mkEnableOption "Operit2 独立传输层中继与 STUN 服务";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/relay.nix { };
      defaultText = lib.literalExpression "pkgs.operit2-relay";
      description = "提供 `operit-relay` 可执行文件的包。";
    };

    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      example = "127.0.0.1";
      description = ''
        WebSocket 与 `/healthz` 的 TCP 监听地址。
        置于 Caddy/Nginx TLS 反向代理之后时建议设为 `127.0.0.1`。
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 37197;
      description = "TCP 监听端口（`/operit/relay/v3` 与 `/healthz`）。";
    };

    stunBindAddress = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "0.0.0.0";
      description = ''
        UDP STUN 监听地址；为 `null` 时跟随 `bindAddress`。
        TLS 反向代理不能转发 UDP，若 `bindAddress` 设为 `127.0.0.1`，可在此单独设为公网或 `0.0.0.0`。
      '';
    };

    stunPort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = null;
      example = 37197;
      description = "UDP STUN 监听端口；为 `null` 时跟随 `port`。";
    };

    stunUrls = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "stun:relay.example.com:37197" ];
      description = "通告给客户端的公网 STUN URL 列表（上游限制最多 4 个）；留空时客户端使用中继域名与端口。";
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      example = "/etc/operit-relay.env";
      description = ''
        包含 `OPERIT_RELAY_TOKEN=...`（必填，24–256 字节）及可选 `OPERIT_RELAY_ADMIN_TOKEN=...`、`OPERIT_RELAY_ADMIN_BIND=...` 的环境变量文件。
        放在 `/nix/store` 之外以防密钥被同机其他用户读取。
      '';
    };

    openFirewall = lib.mkEnableOption "自动在防火墙放行非回环的 TCP 中继与 UDP STUN 端口";
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.length cfg.stunUrls <= 4;
        message = "services.operit2-relay.stunUrls 最多允许配置 4 个 STUN URL。";
      }
    ];

    systemd.services.operit2-relay = {
      description = "Operit2 standalone device relay";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];

      environment = {
        OPERIT_RELAY_BIND = formatEndpoint cfg.bindAddress cfg.port;
        OPERIT_RELAY_STUN_BIND = formatEndpoint effectiveStunBind effectiveStunPort;
      }
      // lib.optionalAttrs (cfg.stunUrls != [ ]) {
        OPERIT_RELAY_STUN_URLS = lib.concatStringsSep "," cfg.stunUrls;
      };

      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        EnvironmentFile = cfg.environmentFile;
        ExecStart = "${cfg.package}/bin/operit-relay";
        Restart = "on-failure";
        RestartSec = 3;
        # 上游 tools/apps/external/relay/src/main.rs 监听 SIGINT（ctrl_c）优雅退出。
        KillSignal = "SIGINT";
        TimeoutStopSec = 20;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
        ];
        CapabilityBoundingSet = "";
        UMask = "0077";
      };
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      # 若 TCP 监听在回环（供反代转接 WSS），只放行 UDP STUN，避免暴露明文 WS 端口。
      allowedTCPPorts = lib.optional (!isLoopback cfg.bindAddress) cfg.port;
      allowedUDPPorts = lib.optional (!isLoopback effectiveStunBind) effectiveStunPort;
    };
  };
}
