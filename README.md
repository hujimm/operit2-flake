# operit2-flake

[Operit2](https://github.com/AAswordman/Operit2) 的 Nix 打包，直接基于上游预编译 Linux 归档构建两个产物：

| 产物 | 说明 |
| --- | --- |
| `operit2-desktop` | Flutter 桌面 GUI（含定制引擎、Rust bridge、本地推理及全部内置插件） |
| `operit2-cli` | CLI / TUI、`gateway` 网关及可常驻的无界面 Link 节点 |

当前支持 `x86_64-linux`。许可与上游一致，见 [LICENSE](./LICENSE)（AGPL-3.0）。

## 快速开始

### 1. 若当前版本未配置公开下载 URL（使用本地归档）

先向 Nix store 注册你手头对应的归档文件（仅需执行一次）：

```sh
nix store add-file /path/to/operit2-cli-linux-x86_64-2.0.0-preview.50.tar.gz
nix store add-file /path/to/operit2-app-linux-x86_64-2.0.0-preview.50.tar.gz
```

随后即可秒级构建并运行：

```sh
nix build .#operit2-cli
nix build .#operit2-desktop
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
  # Home Manager 里同样：home.packages = [ pkgs.operit2-desktop ];
}
```

### 3. 服务器：常驻无界面 Link 节点

```nix
{ inputs, ... }: {
  imports = [ inputs.operit2.nixosModules.link ];

  services.operit2-link = {
    enable = true;
    user = "orion";                  # 必填：以你的用户身份运行，数据写你的 HOME
    bindAddress = "10.144.144.1";    # 组网场景绑虚拟网卡地址
    firewallInterfaces = [ "tun0" ]; # 只对组网网卡放行
  };
}
```

模块负责四件事：

- 以 `user` 身份常驻运行 `operit2 cli link listen <transports> --bind ... --fixed-port --no-discovery`
- 注入 `HOME`（operit2 数据目录位于 `~/.local/share/operit2` 与 `~/.config/operit2`）
- 使用 `SIGINT` 优雅停止
- 按 `firewallInterfaces` 仅对指定网卡放行端口

`operit2 cli link listen` 会启动本地控制通道，同一用户下执行管理命令会自动附着到运行中的服务实例：

```sh
operit2 cli link peers       # 查看已配对设备
operit2 cli link qr          # 打印当前实例的配对二维码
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

## 升级版本

```sh
# 本地归档升级（自动 add-file、算哈希、更新 pkgs/source.nix）
python3 pkgs/update.py \
  --cli /path/to/operit2-cli-linux-x86_64-X.tar.gz \
  --app /path/to/operit2-app-linux-x86_64-X.tar.gz

# 或当上游 GitHub Release 已附带 Linux 归档时
python3 pkgs/update.py --tag v2.0.0-preview.52
```

## 输出

- `packages.x86_64-linux.operit2-cli`（`default`）
- `packages.x86_64-linux.operit2-desktop`
- `overlays.default`：注入 `pkgs.operit2-cli` / `pkgs.operit2-desktop`
- `nixosModules.link` / `nixosModules.default`：`services.operit2-link`
- `formatter.x86_64-linux`：`nixfmt`
- `devShells.x86_64-linux.default`：`nixd` / `nixfmt` / `statix` / `deadnix`
- `checks.x86_64-linux`：`module-eval`（当归档配有公开 `url` 时自动包含 `operit2-cli` 与 `operit2-desktop`）

维护说明见 [AGENTS.md](./AGENTS.md)。
