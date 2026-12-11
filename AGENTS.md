# AGENTS.md — operit2-flake

[Operit2](https://github.com/AAswordman/Operit2) 的公开 Nix Flake 分发仓库（`github:hujimm/operit2-flake`）。
仅消费上游预编译 Linux 归档（`operit2-cli-linux-x86_64-*.tar.gz` 与 `operit2-app-linux-x86_64-*.tar.gz`），
通过 `autoPatchelfHook`、`wrapGAppsHook3` 与 `makeWrapper` 适配到 NixOS。
用户向说明见 [README.md](./README.md)。

## 硬性规矩

- **永久路线红线**：只跟踪上游预编译 Linux 归档（正式版前由维护者手动获取作者归档并托管在本仓库 GitHub Releases 分发；正式版发布后切换至上游官方 Release）；**严禁回退到从源码编译**。
- **公开分发铁律**：公开 `main` 分支的 `pkgs/sources.json` 中所有条目必须配有公开 `url`（禁止将 `url: null` 的 `requireFile` 状态推到 `main`，仅本地预检阶段可临时使用）；**严禁将 `.tar.gz` 提交进 Git**（单文件 > 100 MB 且 `.gitignore` 已忽略 `operit2-*.tar.gz`）。
- **工具链约定**：
  - 格式化必须显式传文件：`nix fmt -- $(git ls-files '*.nix')` 与 `nix fmt -- --check $(git ls-files '*.nix')`（禁止裸跑 `nix fmt`，新版 `nixfmt` 无参数会阻塞等待 stdin）。
  - 静态检查：`nix develop -c sh -c 'statix check . && deadnix .'`。
  - 访问 GitHub 一律用 `gh` / `git`，禁止裸 `curl` 请求 GitHub API/raw。
  - 系统切换（`nixos-rebuild`）由用户自行执行。
- **闭包与 Wrapper 审计**：每次大版本升级后，必须用 `nix-store -q --references ./result | sort` 检查无死 `buildInputs`（未在闭包中出现且非 `dlopen`/hook 所需），并检查 `./result/bin/operit2-desktop` wrapper 无重复或失效环境变量。
- **工作区洁净**：本地 `.tar.gz` 上传 Release 并验证通过后立即删除（本机 `/nix/store` 与 GitHub Releases 均有备份）；提交前清理 `./result*`。
- **编码与注释**：注释用中文，解释「为什么」，不写「做了什么」；不引入 `finalAttrs`、空 `maintainers` 或多余 option。

## 仓库结构

```
flake.nix                 # packages / overlays / apps / nixosModules / formatter / checks
checks.nix                # 自动化验收：冒烟测试、wrapper/路径断言、闭包体积预算与 module-eval
pkgs/sources.json         # 唯一版本清单数据：version / filename / url / hash
pkgs/source.nix           # 归档获取逻辑（fetchurl / 本地 pre-flight requireFile）与 meta
pkgs/cli.nix              # CLI / TUI / Link 节点（打包预编译 cli 归档）
pkgs/desktop.nix          # Flutter 桌面 GUI（打包预编译 app 归档，两段隔离 patchelf 与闭包裁剪）
pkgs/update.py            # 升级脚本：--publish 公开发布 / 本地试构建 / 上游 --tag
modules/nixos-link.nix    # services.operit2-link（唯一的模块）
```

**只保留一个模块**：只有它做了 systemd 才知道的事（用户、HOME、SIGINT、防火墙）。
只装 CLI/GUI 不需要模块，`environment.systemPackages = [ pkgs.operit2-desktop ]` 即可。
配对、Space 成员、凭据是运行时状态，不要做成 option。

## 打包设计与关键约束

### 1. 数据逻辑分离与归档获取（`pkgs/sources.json` + `pkgs/source.nix`）

- 清单数据全部存放在纯 JSON `pkgs/sources.json`，`pkgs/update.py` 直接读写 JSON，不正则修改 `.nix` 文件。
- `url != null` 走 `fetchurl`（公开分支唯一合法状态）；本地预检时 `url == null` 走 `requireFile`（显式覆写 `meta.license = lib.licenses.agpl3Only` 避免被 nixpkgs 误判为 unfree）。
- `flake.nix` 的 `checks` 仅在 `source.hasRemoteUrl` 为 `true` 时纳入包构建检查，确保公开 `main` 在 CI 上完整构建两个包，而本地未发布预检分支仍可通过 `module-eval`。

### 2. `operit2-cli`（`pkgs/cli.nix`）

- `operit2` 为 static-pie，随包附带的 `operit-linux-ui/bin/operit-linux-ui-provider` 全部私有依赖（含 `libstdc++`、`libgcc_s`）都在 `operit-linux-ui/lib/` 内，因此无需额外 `buildInputs`。
- `operit2` 与 `operit-linux-ui/` 必须同级安装在 `$out/libexec/operit2/`，满足 `hosts/linux/src/ui_provider.rs` 通过 `current_exe().parent()/operit-linux-ui` 查找的约定。

### 3. `operit2-desktop`（`pkgs/desktop.nix`）

- **两段隔离 `autoPatchelf`（`dontAutoPatchelf = true`）**：主体文件使用 nixpkgs GTK3 / WebKitGTK 4.1 / FFmpeg 6 / GStreamer；`operit-linux-ui/` 自带 Debian 编译的私有 GTK / GStreamer / PipeWire 库。混用同一搜索路径会导致主程序 `libwebkit2gtk-4.1` 误链接私有 `libgtk-3.so.0` 产生符号冲突，必须在 `postFixup` 用两个独立子 shell 分别执行 `autoPatchelf`。
- **禁止 `wrapGAppsHook3` 扫描 `libexec/`（`dontWrapGApps = true`）**：`operit2-cli` 与 `operit-core` 原生启动器将 `/proc/self/exe` 替换为 `.runtime` 后缀定位根目录；被改名为 `.operit2-cli-wrapped` 会启动失败。通过 `dontWrapGApps = true` 保留文件名，`gappsWrapperArgsHook` 仍在 `preFixup` 填充 `gappsWrapperArgs`，最后在 `postFixup` 单层 `makeWrapper` `$out/bin/operit2-desktop`。
- **GStreamer 多输出注意**：`wrapGAppsHook3` 会自动为 `buildInputs` 中的 `gst_all_1.*` 注入正确的 `GST_PLUGIN_SYSTEM_PATH_1_0`，禁止再手动 `--prefix GST_PLUGIN_SYSTEM_PATH_1_0`（不仅重复，且 `gst_all_1.gstreamer` 默认输出 `-bin` 中并无 `lib/gstreamer-1.0`）。
- **桌面闭包裁剪**：
  - `tesseract` 仅启用 `eng` / `chi_sim` / `jpn` / `kor`（上游 `linux_ocr` 仅调用这四种语言，避免拉入约 1 GiB 全量语言包）；
  - `espeak-ng` 关闭 `mbrolaSupport`（避免拉入约 645 MiB mbrola 语音库，上游仅使用内置语音）；
  - 使用 `ffmpeg_6-headless`（仅 `libfvp.so` 需要 `libavcodec.so.60` 与 `libavutil.so.58`，避免完整版连带拉入 SDL、zenity 与 gtk4）。

### 4. 闭包预算（`checks.nix`）

- `cli-closure-budget` 与 `desktop-closure-budget` 通过 `pkgs.closureInfo` 监控总 NAR 闭包大小（按实测值 × 1.15 向上取整至 MiB 设限）。升级若触发超预算报错，先用 `nix path-info -rSh` / `nix why-depends` 审计新增依赖是否合理，确认无误后再调整预算常量。

## 发布与升级流程

`nix run .#update` 会依次调用 `pkgs/update.py` 更新清单、构建双端产物并执行 `nix flake check -L`（不自动提交）。

### 1. 正式版前（作者提供本地归档 → 本仓库 Release 公开分发）

```sh
# 第一步（可选）：本地先试构建验通（写入 url: null 后仅校验 module-eval，构建需手动 nix build）
python3 pkgs/update.py --cli <cli.tar.gz> --app <app.tar.gz>
nix build .#operit2-cli .#operit2-desktop --no-link -L

# 第二步：上传至 hujimm/operit2-flake GitHub Release、写入公开 URL 并自动构建验收
nix run .#update -- --cli <cli.tar.gz> --app <app.tar.gz> --publish
```

### 2. 正式版后（上游 GitHub Release 已附带 Linux 归档）

```sh
nix run .#update -- --tag v2.0.0
```

## 全量验收命令

```sh
nix fmt -- --check $(git ls-files '*.nix')
nix flake check -L
```

`checks.nix` 已覆盖：`operit2-cli`、`operit2-desktop`、`cli-smoke`（CLI 子命令帮助）、`desktop-smoke`（`operit2-cli --help`、无 `.operit2-cli-wrapped`、`GST_PLUGIN_SYSTEM_PATH_1_0` 无重复路径且无 `-bin/lib/gstreamer-1.0`、tesseract 4 种语言就绪）、`cli-closure-budget`、`desktop-closure-budget` 与 `module-eval`。静态检查可另行运行 `nix develop -c sh -c 'statix check . && deadnix .'`。
