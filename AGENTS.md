# AGENTS.md — operit2-flake

[Operit2](https://github.com/AAswordman/Operit2) 的 Nix 打包仓库。直接消费上游 CI 产出的
预编译 Linux 归档（`operit2-cli-linux-x86_64-*.tar.gz` 与 `operit2-app-linux-x86_64-*.tar.gz`），
通过 `autoPatchelfHook`、`wrapGAppsHook3` 与 `makeWrapper` 适配到 NixOS。
用户向说明见 [README.md](./README.md)。

## 硬性规则

- 构建与检查在本仓库本地执行：`nix build .#operit2-cli`、`nix build .#operit2-desktop`、
  `nix flake check`、`nix fmt`。系统切换（`nixos-rebuild`）由用户自行执行。
- 访问 GitHub 用 `gh`/`git`，禁止裸 `curl` 请求 GitHub API/raw。
- **严禁把 `.tar.gz` 归档提交进 Git**：`.gitignore` 已忽略 `operit2-*.tar.gz`。
- 注释用中文，解释「为什么」，不写「做了什么」。
- 不引入 nixpkgs 风格的形式主义：没有自引用就不套 `finalAttrs`；不写空的
  `maintainers`；不为了「像上游」加假 option。

## 仓库结构

```
flake.nix                 # packages / overlays / nixosModules / formatter / checks
pkgs/source.nix           # 唯一版本 pin：version / filename / url / hash 与共享 meta
pkgs/cli.nix              # CLI / TUI / Link 节点（打包预编译 cli 归档）
pkgs/desktop.nix          # Flutter 桌面 GUI（打包预编译 app 归档，两段隔离 patchelf）
pkgs/update.py            # 升级：注册本地归档或从 Release tag 同步 URL 与哈希
modules/nixos-link.nix    # services.operit2-link（唯一的模块）
```

**只保留一个模块**：只有它做了 systemd 才知道的事（用户、HOME、SIGINT、防火墙）。
只装 CLI/GUI 不需要模块，`environment.systemPackages = [ pkgs.operit2-desktop ]` 即可。
配对、Space 成员、凭据是运行时状态，不要做成 option。

## 打包设计与关键约束

### 1. 归档来源双模式（`pkgs/source.nix`）

- 当 `url != null` 时使用 `fetchurl` 自动下载；
- 当 `url == null`（例如尚未挂到公开 GitHub Release 的测试归档）时使用 `requireFile`
  （覆写 `meta.license = lib.licenses.agpl3Only` 避免被 nixpkgs 误判为 unfree），要求预先运行
  `nix store add-file /path/to/<filename>` 将归档写入本机 Nix store。
- `flake.nix` 的 `checks` 仅在 `source.hasRemoteUrl` 为 `true` 时把 `operit2-cli` 与
  `operit2-desktop` 纳入 `nix flake check`，确保 `url == null` 时无本地归档的 CI 也能正常通过
  `module-eval` 与格式检查。

### 2. `operit2-cli`（`pkgs/cli.nix`）

- 归档内 `operit2` 为 static-pie 可执行文件，随包附带 `operit-linux-ui/bin/operit-linux-ui-provider`
  及其私有动态库 `operit-linux-ui/lib/`。
- `operit2` 与 `operit-linux-ui/` 必须安装在同级目录（`$out/libexec/operit2/`），因为运行时
  `hosts/linux/src/ui_provider.rs` 通过 `current_exe().parent()/operit-linux-ui` 定位它。
- 对外仅暴露 `$out/bin/operit2`（wrapper 注入 `runtimeTools` PATH）与 `operit` 软链。

### 3. `operit2-desktop`（`pkgs/desktop.nix`）

- **两段隔离 `autoPatchelf`（`dontAutoPatchelf = true`）**：
  主程序与插件（`operit2`、`operit2-cli`、`operit-core`、`lib/`）使用 nixpkgs 的 GTK3 / WebKitGTK 4.1 /
  FFmpeg 6 / GStreamer 等运行库；而 `operit-linux-ui/` 自带 Debian 编译的私有 GTK / GStreamer / PipeWire 库。
  若混用同一搜索路径，主程序的 `libwebkit2gtk-4.1` 会误链接到私有 `libgtk-3.so.0` 导致符号冲突。
  因此 `postFixup` 用两个独立子 shell 分别执行 `autoPatchelf`。
- **禁止 `wrapGAppsHook3` 扫描 `libexec/`（`dontWrapGApps = true`）**：
  `operit2-cli` 与 `operit-core` 原生启动器通过 `/proc/self/exe` 替换为 `.runtime` 后缀查找应用根目录；
  若被 `wrapGAppsHook3` 改名为 `.operit2-cli-wrapped`，会导致找不到 `.operit2-cli-wrapped.runtime` 而启动失败。
  设为 `dontWrapGApps = true` 后，`gappsWrapperArgsHook` 仍会在 `preFixup` 填充 `gappsWrapperArgs`，
  最后在 `postFixup` 统一用 `makeWrapper` 为唯一的 `$out/bin/operit2-desktop` 注入运行环境。

## 升级流程

### 本地归档升级（作者提供压缩包）

```sh
python3 pkgs/update.py \
  --cli operit2-cli-linux-x86_64-2.0.0-preview.50.tar.gz \
  --app operit2-app-linux-x86_64-2.0.0-preview.50.tar.gz
```

脚本会自动 `nix store add-file`、计算 SRI 哈希并重写 `pkgs/source.nix`。

### 远端 Release 升级（上游 Release 已附带 Linux 归档时）

```sh
python3 pkgs/update.py --tag v2.0.0-preview.52
```

## 验证

```sh
nix fmt -- --check $(git ls-files '*.nix')
nix build .#operit2-cli -L
./result/bin/operit2 --help
./result/bin/operit2 gateway help
./result/bin/operit2 cli link --help
nix build .#operit2-desktop -L
./result/libexec/operit2-desktop/operit2-cli --help
nix flake check -L
```
