# AGENTS.md — operit2-flake

[Operit2](https://github.com/AAswordman/Operit2) 的公开 Nix Flake 分发仓库（`github:hujimm/operit2-flake`）。
仅消费上游预编译 Linux 归档（`operit2-cli-linux-x86_64-*.tar.gz`、`operit2-app-linux-x86_64-*.tar.gz` 与 `operit2-relay-linux-x86_64-*.tar.gz`），
通过 `autoPatchelfHook`、`wrapGAppsHook3` 与 `makeWrapper` 适配到 NixOS（`operit2-relay` 为静态 musl 二进制直接安装）。
用户向说明见 [README.md](./README.md)。

## 硬性规矩

- **永久路线红线**：只跟踪上游预编译 Linux 归档（`v2.0.0-rc.1` 起直接跟踪上游官方 Release 直链；`flake.nix` 按 `pkgs/sources.json` 实际存在的资产动态导出支持架构，`2.0.0-rc.2` 仅提供 `x86_64-linux`，`relay` 沿用 `2.0.0-rc.1`；若未来出现未公开测试包再临时托管在本仓库 GitHub Releases 分发）；**严禁回退到从源码编译**。
- **公开分发铁律**：公开 `main` 分支的 `pkgs/sources.json` 中所有条目必须配有公开 `url`（禁止将 `url: null` 的 `requireFile` 状态推到 `main`，仅本地预检阶段可临时使用）；**严禁将 `.tar.gz` 提交进 Git**（单文件 > 100 MB 且 `.gitignore` 已忽略 `operit2-*.tar.gz`）。
- **工具链约定**：
  - 格式化必须显式传文件：`nix fmt -- $(git ls-files '*.nix')` 与 `nix fmt -- --check $(git ls-files '*.nix')`（禁止裸跑 `nix fmt`，新版 `nixfmt` 无参数会阻塞等待 stdin）。
  - 静态检查：`nix develop -c sh -c 'statix check . && deadnix .'`。
  - 访问 GitHub 一律用 `gh` / `git`，禁止裸 `curl` 请求 GitHub API/raw。
  - 系统切换（`nixos-rebuild`）由用户自行执行。
- **闭包与 Wrapper 审计**：每次升级后 `nix flake check -L` 必须全绿（wrapper、闭包与冒烟测试已由 `checks.nix` 自动断言）；一旦超出预算或新增运行时依赖，先用 `nix path-info -rSh`、`nix why-depends`、`nix-store -q --references` 审计，确认合理后再调 `checks.nix` 顶部的预算常量。
- **工作区洁净**：本地 `.tar.gz` 上传 Release 并验证通过后立即删除（本机 `/nix/store` 与 GitHub Releases 均有备份）；提交前清理 `./result*`。
- **编码与注释**：注释用中文，解释「为什么」，不写「做了什么」；不引入 `finalAttrs`、空 `maintainers` 或多余 option。

## 仓库结构

```
flake.nix                 # packages / overlays / apps / nixosModules / formatter / checks
checks.nix                # 自动化验收：冒烟测试、wrapper/路径断言、闭包体积预算与模块求值
pkgs/sources.json         # 唯一版本清单数据：version / filename / url / hash
pkgs/source.nix           # 归档获取逻辑（fetchurl / 本地 pre-flight requireFile）与 meta
pkgs/cli.nix              # CLI / TUI / Link 节点（打包预编译 cli 归档）
pkgs/desktop.nix          # Flutter 桌面 GUI（打包预编译 app 归档，两段隔离 patchelf 与闭包裁剪）
pkgs/relay.nix            # 独立无状态传输中继与 STUN 服务（静态 musl 二进制）
pkgs/update.py            # 升级脚本：--publish 公开发布 / 本地试构建 / 上游 --tag
modules/nixos-link.nix    # services.operit2-link（有状态 CoreNode Space 成员）
modules/nixos-relay.nix   # services.operit2-relay（无状态传输层中继 + STUN）
```

**只保留两个职责正交的服务端模块**：`modules/nixos-link.nix`（有状态 CoreNode Space 成员）与 `modules/nixos-relay.nix`（无状态传输层中继 + STUN）。
只装 CLI/GUI 不需要模块，`environment.systemPackages = [ pkgs.operit2-desktop ]` 即可。
配对、Space 成员、凭据是运行时状态，不要做成 option；`modules/nixos-link.nix` 使用 `dbus-run-session`（上游 `plugin_sdk_ipc.rs` 启动必连 session D-Bus，无头系统服务缺少 `DBUS_SESSION_BUS_ADDRESS`）、`SIGTERM`（`TimeoutStopSec = 20`）与 `OPERIT_CLI_SECRET_STORE=file`，且在 `strictSandbox = true` 时设 `ReadWritePaths = [ userHome "/tmp" ]` 并刻意不启用 `PrivateTmp`（保证 `dbus-daemon` 及无 `XDG_RUNTIME_DIR` 时经 `/tmp` 附着控制 socket 可用）；`modules/nixos-relay.nix` 使用 `DynamicUser`、`KillSignal = "SIGINT"`、`EnvironmentFile` 隔离中继密钥，且反代回环模式不对外放行明文 TCP 端口。

## 打包设计与关键约束

### 1. 数据逻辑分离与归档获取（`pkgs/sources.json` + `pkgs/source.nix`）

- 清单数据全部存放在纯 JSON `pkgs/sources.json`，`pkgs/update.py` 直接读写 JSON，不正则修改 `.nix` 文件。
- `url != null` 走 `fetchurl`（公开分支唯一合法状态）；本地预检时 `url == null` 走 `requireFile`（显式覆写 `meta.license = lib.licenses.agpl3Only` 避免被 nixpkgs 误判为 unfree）。
- `checks.nix` 中的包构建、冒烟测试与闭包预算检查仅在 `source.hasRemoteUrl` 为 `true` 且当前架构存在对应资产时纳入；`module-eval` 始终运行，`relay-module-eval` 仅在存在 `operit2-relay` 资产的架构启用，确保公开 `main` 在 CI 上完整验收且不暴露不可构建的跨架构属性。

### 2. `operit2-cli` / `operit2-cli-headless`（`pkgs/cli.nix`）

- `operit2` 在 `2.0.0-rc.2` 起为 Debian 12/glibc 动态可执行文件，其 `libstdc++.so.6`/`libgcc_s.so.1` 与随包附带的 `operit-linux-ui/bin/operit-linux-ui-provider` 全部私有依赖都在 `operit-linux-ui/lib/` 内，因此无需额外 `buildInputs`。
- `operit2` 与 `operit-linux-ui/` 必须同级安装在 `$out/libexec/operit2/`，满足 `hosts/linux/src/ui_provider.rs` 通过 `current_exe().parent()/operit-linux-ui` 查找的约定。
- 通过 `withScriptingRuntimes ? true` 派生出 `operit2-cli-headless`（移除 `xdg-utils`、`nodejs`、`python3`，省去约 417 MiB），供仅作 Relay/存储副本的服务端使用。

### 3. `operit2-desktop`（`pkgs/desktop.nix`）

- **移除冗余 `lib/fvp-codecs/`**：`2.0.0-rc.2` 起上游桌面归档随附 Debian/Ubuntu 版 `lib/fvp-codecs/`（含 `glib`/`cairo`/`libstdc++` 等），会被 `autoPatchelf` 递归劫持并污染主程序 RPATH；在 `installPhase` 中直接移除该目录并复用 nixpkgs 的 `ffmpeg_6-headless` + `libva`（`checks.nix` 的 `desktop-smoke` 已断言其不存在），同时省去约 110 MiB 闭包。
- **两段隔离 `autoPatchelf`（`dontAutoPatchelf = true`）**：主体文件使用 nixpkgs GTK3 / WebKitGTK 4.1 / FFmpeg 6 / GStreamer；`operit-linux-ui/` 自带 Debian 编译的私有 GTK / GStreamer / PipeWire 库。混用同一搜索路径会导致主程序 `libwebkit2gtk-4.1` 误链接私有 `libgtk-3.so.0` 产生符号冲突，必须在 `postFixup` 用两个独立子 shell 分别执行 `autoPatchelf`。
- **禁止 `wrapGAppsHook3` 扫描 `libexec/`（`dontWrapGApps = true`）**：`operit2-cli` 与 `operit-core` 原生启动器将 `/proc/self/exe` 替换为 `.runtime` 后缀定位根目录；被改名为 `.operit2-cli-wrapped` 会启动失败。通过 `dontWrapGApps = true` 保留文件名，`gappsWrapperArgsHook` 仍在 `preFixup` 填充 `gappsWrapperArgs`，最后在 `postFixup` 单层 `makeWrapper` `$out/bin/operit2-desktop`；同时用 `makeWrapper` 暴露 `$out/bin/operit2-desktop-cli`（命名避开 `operit2-cli` 的 `operit2`/`operit` 防冲突，且不破坏 `.runtime` 查找）。
- **GStreamer 多输出注意**：`wrapGAppsHook3` 会自动为 `buildInputs` 中的 `gst_all_1.*` 注入正确的 `GST_PLUGIN_SYSTEM_PATH_1_0`，禁止再手动 `--prefix GST_PLUGIN_SYSTEM_PATH_1_0`（不仅重复，且 `gst_all_1.gstreamer` 默认输出 `-bin` 中并无 `lib/gstreamer-1.0`）。
- **桌面闭包裁剪与兼容垫片**：
  - `tesseract` 仅启用 `eng` / `chi_sim` / `jpn` / `kor`（上游 `linux_ocr` 仅调用这四种语言，避免拉入约 1 GiB 全量语言包）；
  - `espeak-ng` 关闭 `mbrolaSupport`（避免拉入约 645 MiB mbrola 语音库，上游仅使用内置语音）；
  - 使用 `ffmpeg_6-headless`（仅 `libfvp.so` 需要 `libavcodec.so.60` 与 `libavutil.so.58`，避免完整版连带拉入 SDL、zenity 与 gtk4）；
  - 上游 `hosts/linux/src/tools/system/mod.rs` 硬编码调用已被 `nixpkgs` 移除的 `gnome-screenshot -f <path>`，改为提供轻量 `grim` 兼容垫片（X11 下回退 `scrot`）。

### 4. `operit2-relay`（`pkgs/relay.nix`）与闭包预算（`checks.nix`）

- `operit2-relay` 打包上游静态链接 musl 可执行文件（`dontPatchELF = true`、`dontStrip = true`），无任何外部运行库依赖（`0.3.0` 约 3.3 MiB）。
- `cli-closure-budget`、`cli-headless-closure-budget`、`desktop-closure-budget` 与 `relay-closure-budget` 通过 `pkgs.closureInfo` 监控总 NAR 闭包大小（按实测值 × 1.15 向上取整至 MiB 设限），预算常量定义在 `checks.nix` 顶部。

## 发布与升级流程

- 仓库已配置 `.github/workflows/check.yml`（push/PR 校验锁定 `nixpkgs`，每周一 `03:00 UTC` 与 `workflow_dispatch` 额外以最新 `nixos-unstable` 巡检防删包）与 `.github/workflows/auto-update.yml`（每 12 小时定时 + `workflow_dispatch` 手动触发）：检测到上游存在含 Linux x86_64 `cli`/`app` 归档的新 Release 时，自动执行 `python3 pkgs/update.py --tag <tag>` 与完整验收，通过则提正式 PR，失败则提 Draft PR 附运行日志链接。

`nix run .#update` 会依次调用 `pkgs/update.py` 更新清单、构建全部产物并执行 `nix flake check -L`（不自动提交）。

### 1. 正式版前（作者提供本地归档 → 本仓库 Release 公开分发）

```sh
# 可选：本地预检（url: null，归档自动 nix store add-file，构建 + checks 一并跑）
nix run .#update -- --cli <cli.tar.gz> --app <app.tar.gz> --relay <relay.tar.gz>

# 发布：上传至 hujimm/operit2-flake GitHub Release、写入公开 URL、构建并验收
nix run .#update -- --cli <cli.tar.gz> --app <app.tar.gz> --relay <relay.tar.gz> --publish
```

注意：本地预检后 `pkgs/sources.json` 中是 `url: null`，**不得提交**，必须跑完 `--publish` 才能提交。- `pkgs/update.py` 的 `--tag` 模式会自动扫描上游 Release 中 `x86_64-linux`（必选 `cli`/`app`；`relay` 若当前 tag 未附带则自动沿用旧清单并显式写入其 `"version"`）与 `aarch64-linux`（可选）资产并整体替换各架构条目。

### 2. 正式版后（上游 GitHub Release 已附带 Linux 归档）

```sh
nix run .#update -- --tag v2.0.0
```

## 全量验收命令

```sh
nix fmt -- --check $(git ls-files '*.nix')
nix develop -c sh -c 'statix check . && deadnix .'
nix flake check -L
```

- `checks.nix` 已覆盖：`operit2-cli`、`operit2-cli-headless`、`operit2-desktop`、`operit2-relay`、`cli-smoke`、`cli-headless-smoke`（含无 `python3`/`nodejs` 断言）、`desktop-smoke`（含 `operit2-desktop-cli --help`、无 `.operit2-cli-wrapped`、无 `lib/fvp-codecs`、通用 RPATH 隔离与无嵌套私有 `.so` 子目录断言、`GST_PLUGIN_SYSTEM_PATH_1_0` 无重复路径且无 `-bin/lib/gstreamer-1.0`、tesseract 4 种语言就绪）、`relay-smoke`、`cli-closure-budget`、`cli-headless-closure-budget`、`desktop-closure-budget`、`relay-closure-budget`、`module-eval`（同时校验默认配置与 `strictSandbox = true`）与 `relay-module-eval`（同时校验直连与反代模式）。
