# operit2-flake

[Operit2](https://github.com/AAswordman/Operit2) 的 Nix Flake（`github:hujimm/operit2-flake`），直接基于上游预编译 Linux 归档构建四个产物：

| 产物 | 说明 | 闭包大小 |
| --- | --- | --- |
| `operit2-desktop` | Flutter 桌面 GUI（另附带不冲突的 `operit2-desktop-cli` 命令，`x86_64-linux`） | 约 1.8 GiB |
| `operit2-cli` | 完整 CLI / TUI、`gateway` 网关及无界面 Link 节点（按上游 Release 动态提供架构，当前 `x86_64-linux`） | 约 863 MiB |
| `operit2-cli-headless` | 精简服务端包（移除 `python3`/`nodejs`/`xdg-utils`），面向 CoreNode Relay 与轻量服务器（当前 `x86_64-linux`） | 约 446 MiB |
| `operit2-relay` | 独立无状态传输中继与 STUN/ICE 协调服务（静态 musl 二进制，`x86_64-linux`，当前沿用 `2.0.0-rc.1` / `0.3.0`） | 约 3.3 MiB |

许可与上游一致，见 [LICENSE](./LICENSE)（AGPL-3.0）。当前已直接跟踪上游 [AAswordman/Operit2](https://github.com/AAswordman/Operit2/releases) 官方 Release 预编译 Linux 归档直链（`v2.0.0-rc.1` 起不再依赖镜像托管；上游某次发版未附带 `relay` 时自动沿用清单中保留的版本条目）。

## 快速开始

### 1. 直接运行或构建

```sh
# 直接运行 CLI（default 产物）
nix run github:hujimm/operit2-flake -- --help

# 直接运行桌面 GUI
nix run github:hujimm/operit2-flake#operit2-desktop
```

### 2. 在 NixOS / Home Manager 中引用

```nix
# flake.nix
inputs.operit2 = {
  url = "github:hujimm/operit2-flake";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

```nix
{ inputs, pkgs, ... }: {
  nixpkgs.overlays = [ inputs.operit2.overlays.default ];
  environment.systemPackages = [ pkgs.operit2-desktop pkgs.operit2-cli ];
  # 只装 operit2-desktop 时，可通过 operit2-desktop-cli 在终端调用随包 CLI（不与 operit2-cli 冲突）。
  # Home Manager 里同样：home.packages = [ pkgs.operit2-desktop ];
}
```

> 说明：NixOS 上 `/nix/store` 只读，上游自带的 `operit2 cli update` 与 `install`/`uninstall` 不适用，软件升级请统一使用 `nix flake update`。

### 3. 服务器：常驻无界面 Link 节点

```nix
{ inputs, pkgs, ... }: {
  imports = [ inputs.operit2.nixosModules.link ];
  nixpkgs.overlays = [ inputs.operit2.overlays.default ];

  services.operit2-link = {
    enable = true;
    package = pkgs.operit2-cli-headless; # 仅作 Relay/存储副本时可用精简版省去 python3/nodejs
    user = "orion";                      # 必填：以你的用户身份运行，数据写你的 HOME
    bindAddress = "10.144.144.1";        # 组网场景绑虚拟网卡地址
    firewallInterfaces = [ "tun0" ];     # 只对组网网卡放行
    strictSandbox = true;                # 仅作 Relay 时开启严格 systemd 沙箱（需运行 Agent 任务则保持 false）
  };
}
```

模块负责五件事：

- 以 `user` 身份通过 `dbus-run-session` 常驻运行 `operit2 cli link listen <transports> --bind ... --fixed-port --no-discovery`（为无桌面会话的系统服务提供私有会话 D-Bus）
- 注入 `HOME`（operit2 数据目录位于 `~/.local/share/operit2` 与 `~/.config/operit2`）与 `OPERIT_CLI_SECRET_STORE=file`（无桌面钥匙串时存为运行目录 0700/0600 文件密钥）
- 使用 `SIGTERM`（20 秒超时）优雅停止
- 按 `firewallInterfaces` 仅对指定网卡放行端口
- 可选启用 `strictSandbox`（开启系统目录只读与内核权限限制；同时放行 `userHome` 与 `/tmp` 并保持禁用 `PrivateTmp`，供 `dbus-daemon` 及无 `XDG_RUNTIME_DIR` 时经 `/tmp` 附着控制通道使用）

`operit2 cli link listen` 会启动本地控制通道，同一用户下执行管理命令会自动附着到运行中的服务实例：

```sh
operit2 cli link peers       # 查看已配对设备
operit2 cli link qr          # 打印当前实例的配对二维码
```

### 4. 公网传输中继：`services.operit2-relay`

`services.operit2-relay` 与上面的 `services.operit2-link` 职责正交：

- `services.operit2-link` 运行完整的 **CoreNode**，加入 Space、持有一份加密聊天与文件副本，解决「设备不同时在线」的异步同步；
- `services.operit2-relay` 运行独立的**无状态传输中继 + STUN/ICE 打洞协调服务**（不加入 Space、不保存任何业务数据），供无公网 IP 或未安装 EasyTier 的设备做公网打洞与 WebSocket 字节转发。

先在服务器上生成访问令牌文件（权限 `0600`，避免密钥进 `/nix/store`）：

```sh
sudo install -m 0600 -o root -g root <(printf 'OPERIT_RELAY_TOKEN=%s\n' "$(openssl rand -hex 32)") /etc/operit-relay.env
```

**方式 A：直连部署（监听公网 TCP+UDP `37197`）**

```nix
{ inputs, ... }: {
  imports = [ inputs.operit2.nixosModules.relay ];

  services.operit2-relay = {
    enable = true;
    environmentFile = "/etc/operit-relay.env";
    openFirewall = true;
  };
}
```

**方式 B：TLS 反代 `wss://` + 独立 UDP STUN（推荐公网域名部署）**

```nix
{ inputs, ... }: {
  imports = [ inputs.operit2.nixosModules.relay ];

  services.operit2-relay = {
    enable = true;
    bindAddress = "127.0.0.1"; # WebSocket 走本地反代（如 Caddy -> wss://relay.example.com）
    stunBindAddress = "0.0.0.0"; # 反代不转发 UDP，STUN 单独监听公网 UDP 37197
    stunUrls = [ "stun:relay.example.com:37197" ];
    environmentFile = "/etc/operit-relay.env";
    openFirewall = true; # bindAddress 为回环时只放行 UDP 37197，不暴露明文 TCP
  };

  services.caddy.virtualHosts."relay.example.com".extraConfig = ''
    reverse_proxy 127.0.0.1:37197
  '';
}
```

## 配对与组网

这两件事只能运行时做，因为上游协议要求两端确认：

```sh
# 1. 在被配对端查看二维码/连接码（或使用 discover 发现）
operit2 cli link qr http --bind 10.144.144.1:37195
# 2. 在另一台设备发起配对并输入六位验证码
operit2 cli link pair <connection-code>
# 3. 加入或管理 Space
operit2 cli link space join <device-name>
operit2 cli link space approve <device-name>
```

可达性交给外部网络（EasyTier、WireGuard、Tailscale 或同机房），因此 `bindAddress` 通常填虚拟网卡地址。

> 实用提示：
> - **专职中继角色**：服务器节点入网后可在管理员设备将其设为 `Relay`（`operit2 cli link control identity set <node-id> Relay`），使其仅负责 24 小时多跳转发与异步存储副本，不承载 Agent 执行。
> - **多设备直连配对**：同一 Space 内若有多台常用客户端（如手机 + 电脑）共连同一台 Relay，建议每台客户端都直接与该 Relay 配对一次以保留持久直连凭证，避免某一台客户端离线后另一台无法直连中继。

## 输出

- `packages.<system>.operit2-cli`（`default`）/ `packages.<system>.operit2-cli-headless`（按 `pkgs/sources.json` 动态导出，`2.0.0-rc.2` 仅含 `x86_64-linux`）
- `packages.x86_64-linux.operit2-desktop`
- `packages.x86_64-linux.operit2-relay`（`2.0.0-rc.2` 上游未发新包，沿用 `2.0.0-rc.1`）
- `apps.<system>.update`：一站式更新清单并触发构建与验收
- `overlays.default`：注入 `pkgs.operit2-cli` / `pkgs.operit2-cli-headless` / `pkgs.operit2-desktop` / `pkgs.operit2-relay`
- `nixosModules.link`（`default`）：`services.operit2-link`
- `nixosModules.relay`：`services.operit2-relay`
- `formatter.<system>`：`nixfmt`
- `devShells.<system>.default`：`nixd` / `nixfmt` / `statix` / `deadnix`
- `checks.<system>`：按各架构实际导出的资产动态纳入包构建、冒烟测试、闭包体积预算与模块求值（`x86_64-linux` 全量 14 项）

## 维护与发布

版本清单数据位于 [pkgs/sources.json](./pkgs/sources.json)，仓库已配置 [.github/workflows/auto-update.yml](./.github/workflows/auto-update.yml) 每 12 小时自动检测上游官方 Release、运行完整验收并提交 PR（也可手动运行 `nix run .#update` 更新清单并验收）；完整维护规范见 [AGENTS.md](./AGENTS.md)。

当前实测闭包体积（`x86_64-linux`，`2.0.0-rc.2`；`relay` 沿用 `2.0.0-rc.1` / `0.3.0`）：桌面版约 1.8 GiB（`1836.6 MiB`，移除冗余 `lib/fvp-codecs` 并复用 nixpkgs `ffmpeg_6-headless` + `libva`，OCR 只带 `eng`/`chi_sim`/`jpn`/`kor`，语音不含 `mbrola`）、CLI 约 863 MiB、精简服务端版 `operit2-cli-headless` 约 446 MiB、独立传输中继 `operit2-relay` 约 3.3 MiB，细节见 [AGENTS.md](./AGENTS.md)。
