# Operit2 Link 节点的 NixOS 模块。
#
# 与 modules/nixos-relay.nix 职责正交，本模块负责 systemd 管理的常驻节点：
#   * 以指定用户常驻运行 `operit2 cli link listen`；
#   * systemd 默认不设 HOME，而 operit2 依赖 HOME 决定数据目录；
#   * 保持监听进程退出信号策略一致（`SIGTERM`）；
#   * 按组网网卡放行端口。
# 只装 CLI 或 GUI 不需要模块：`pkgs.operit2-cli` / `pkgs.operit2-desktop` 一行即可。
#
# 这是服务器模块：mDNS 发现固定关闭，防火墙只按网卡放行（没有"全部接口"开关）。
#
# 运行 `operit2 cli link listen` 时会启动本地管理控制通道，同一用户下执行
# `operit2 cli link peers` / `qr` / `prompts` / `space` 等命令会自动附着到正在运行的
# 实例，无需先停服务。配对六位码与 Space 审批均属于运行时状态，见 README 的「配对与组网」。
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.operit2-link;

  # user 可能是调用者忘了定义的用户；这里给一个类型正确的兜底值，真正的
  # 拦截交给下面的 assertions（否则会在求值期抛 attribute missing）。
  userHome = lib.attrByPath [ cfg.user "home" ] "/var/lib/operit2" config.users.users;

  listenArgs = [
    "cli"
    "link"
    "listen"
    (lib.concatStringsSep "," cfg.transports)
    "--bind"
    "${cfg.bindAddress}:${toString cfg.port}"
    # 固定端口，方便防火墙规则与配对地址稳定；代价是端口被占用时启动失败。
    "--fixed-port"
    # 服务器节点不需要 mDNS；留着只会让局域网里的设备以为这里可被发现。
    "--no-discovery"
  ];
in
{
  options.services.operit2-link = {
    enable = lib.mkEnableOption "Operit2 Link 无界面常驻节点";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/cli.nix { };
      defaultText = lib.literalExpression "pkgs.operit2-cli";
      description = "提供 `operit2` CLI 的包。";
    };

    user = lib.mkOption {
      type = lib.types.str;
      example = "orion";
      description = ''
        运行节点的用户，**必填**，该用户必须已存在。节点数据写在该用户 HOME 下的
        默认目录（`~/.local/share/operit2`、`~/.config/operit2`），同用户下执行
        `operit2 cli link ...` 会通过控制通道复用该服务实例。

        没有默认值是有意的：默认成 root 会让一次漏写变成"agent 以 root 运行"，
        而节点可以执行工具，权限就是该用户的权限。
      '';
    };

    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      example = "10.144.144.1";
      description = ''
        监听地址。设备间是否可达由底层网络决定（EasyTier / WireGuard / 同机房），
        因此组网场景通常绑定虚拟网卡地址，而不是 0.0.0.0。
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 37195;
      description = "Link 监听端口（固定端口）。";
    };

    transports = lib.mkOption {
      type = lib.types.nonEmptyListOf (
        lib.types.enum [
          "tcp"
          "http"
          "ws"
        ]
      );
      # 上游 GUI 的手动配对只提供 HTTP/WebSocket 两种 carrier。
      default = [
        "http"
        "ws"
      ];
      description = "监听哪些传输。`tcp` 不能与 `http`/`ws` 共用同一端口。";
    };

    firewallInterfaces = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "tun0" ];
      description = "只在这些网卡上放行 Link 端口。";
    };

    strictSandbox = lib.mkEnableOption "启用严格 systemd 沙箱（适用于仅作 Relay/存储副本、不执行 Agent 任务的节点）";
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.hasAttr cfg.user config.users.users;
        message = ''
          services.operit2-link.user = "${cfg.user}" 不存在。
          节点数据会写在该用户 HOME 下的默认目录，请先用 users.users.${cfg.user} 定义该用户。
        '';
      }
      {
        assertion = !(builtins.elem "tcp" cfg.transports) || builtins.length cfg.transports == 1;
        message = "services.operit2-link.transports：tcp 不能与 http/ws 共用同一端口。";
      }
    ];

    systemd.services.operit2-link = {
      description = "Operit2 Link node";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      environment = {
        # systemd 服务默认没有 HOME，而 operit2 靠它决定数据目录。
        HOME = userHome;
        # 无界面服务器通常没有桌面 D-Bus 钥匙串，改用运行目录下的文件密钥存储（0700/0600）。
        OPERIT_CLI_SECRET_STORE = "file";
      };

      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        WorkingDirectory = userHome;
        # 上游 hosts/linux/src/plugin_sdk_ipc.rs 启动时会通过 zbus::Builder::session() 连接 session D-Bus；
        # 无界面 systemd 系统服务默认没有 DBUS_SESSION_BUS_ADDRESS，用 dbus-run-session 提供私有会话总线；
        # systemd 默认 PATH 不含 dbus-daemon，必须显式传入 --dbus-daemon。
        ExecStart = lib.escapeShellArgs (
          [
            "${pkgs.dbus}/bin/dbus-run-session"
            "--dbus-daemon=${pkgs.dbus}/bin/dbus-daemon"
            "--"
            "${cfg.package}/bin/operit2"
          ]
          ++ listenArgs
        );
        # hosts/unix/daemon.rs::termination_signal 监听 SIGTERM。
        KillSignal = "SIGTERM";
        TimeoutStopSec = 20;
        Restart = "on-failure";
        RestartSec = 5;
      }
      // lib.optionalAttrs cfg.strictSandbox {
        # 刻意不设 PrivateTmp 且把 /tmp 放进 ReadWritePaths：ProtectSystem = "strict" 默认将 /tmp
        # 设为只读，而 dbus-daemon 绑定总线与未设 XDG_RUNTIME_DIR 时 control.sock 回退都要写入 /tmp。
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ReadWritePaths = [
          userHome
          "/tmp"
        ];
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        LockPersonality = true;
        RestrictSUIDSGID = true;
        RestrictRealtime = true;
      };
    };

    # 把 CLI 装进系统，方便以该用户登录后直接操作同一个实例。
    environment.systemPackages = [ cfg.package ];

    networking.firewall.interfaces = lib.genAttrs cfg.firewallInterfaces (_: {
      allowedTCPPorts = [ cfg.port ];
    });
  };
}
