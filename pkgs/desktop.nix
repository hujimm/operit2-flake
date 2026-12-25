{
  lib,
  stdenv,
  autoPatchelfHook,
  wrapGAppsHook3,
  makeWrapper,
  copyDesktopItems,
  makeDesktopItem,
  callPackage,
  # 主程序与第三方 Flutter 插件运行库（按上游预编译产物 NEEDED 表精确声明）。
  alsa-lib,
  atk,
  ayatana-ido,
  cairo,
  ffmpeg_6-headless,
  fontconfig,
  freetype,
  fribidi,
  gdk-pixbuf,
  glib,
  glib-networking,
  gsettings-desktop-schemas,
  gst_all_1,
  gtk3,
  harfbuzz,
  libayatana-appindicator,
  libayatana-indicator,
  libdbusmenu-gtk3,
  libdrm,
  libepoxy,
  libgbm,
  libGL,
  libpulseaudio,
  libsoup_3,
  libva,
  libxcb,
  lz4,
  pango,
  wayland,
  webkitgtk_4_1,
  libx11,
  xz,
  zlib,
  # 运行时由 `hosts/linux` 调用的外部命令。
  xrandr,
  libnotify,
  xdg-utils,
  procps,
  coreutils,
  bash,
  iproute2,
  inetutils,
  alsa-utils,
  bluez,
  espeak-ng,
  tesseract,
  writeShellApplication,
  grim,
}:
# Flutter 桌面 GUI（直接打包上游预编译 Linux 归档，包含定制原生组合 Flutter 引擎、
# Flutter Bridge、本地推理及全部内置插件）。
let
  source = callPackage ./source.nix { };

  # 上游 linux_ocr 仅传 eng/chi_sim/jpn/kor 四种语言；全量 tessdata 约 1 GiB。
  tesseract' = tesseract.override {
    enableLanguages = [
      "eng"
      "chi_sim"
      "jpn"
      "kor"
    ];
  };

  # mbrola 语音库约 645 MiB；上游仅调用 espeak-ng 内置语音。
  espeak-ng' = espeak-ng.override { mbrolaSupport = false; };

  # 上游 hosts/linux/src/tools/system/mod.rs 硬编码调用 `gnome-screenshot -f <path>`，
  # 而 nixpkgs 已移除归档废弃的 gnome-screenshot；提供极轻量 Wayland（grim）兼容垫片，
  # X11 下若用户 PATH 中有 scrot 则自动回退。
  gnomeScreenshotShim = writeShellApplication {
    name = "gnome-screenshot";
    runtimeInputs = [ grim ];
    text = ''
      output=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          -f | --file)
            shift
            output="''${1:-}"
            ;;
          --file=*)
            output="''${1#--file=}"
            ;;
        esac
        shift || true
      done

      if [ -z "$output" ]; then
        echo "gnome-screenshot shim: missing -f/--file output path" >&2
        exit 2
      fi

      if [ -n "''${WAYLAND_DISPLAY:-}" ]; then
        exec grim "$output"
      fi

      if command -v scrot >/dev/null 2>&1; then
        exec scrot "$output"
      fi

      echo "gnome-screenshot shim: requires Wayland (grim) or X11 scrot in PATH" >&2
      exit 1
    '';
  };

  runtimeTools = [
    xrandr
    libnotify
    xdg-utils
    glib
    procps
    coreutils
    bash
    iproute2
    inetutils
    alsa-utils
    bluez
    espeak-ng'
    tesseract'
    gnomeScreenshotShim
  ];
in
stdenv.mkDerivation {
  pname = "operit2-desktop";
  inherit (source) version;

  src = source.getAsset "app" stdenv.hostPlatform.system;
  sourceRoot = ".";

  nativeBuildInputs = [
    autoPatchelfHook
    wrapGAppsHook3
    makeWrapper
    copyDesktopItems
  ];

  buildInputs = [
    alsa-lib
    atk
    ayatana-ido
    cairo
    # 仅 libfvp.so 需要 libavcodec.so.60 与 libavutil.so.58；完整版会连带拉入 SDL、zenity 与 gtk4。
    ffmpeg_6-headless
    fontconfig
    freetype
    fribidi
    gdk-pixbuf
    glib
    glib-networking
    gsettings-desktop-schemas
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-libav
    gtk3
    harfbuzz
    libayatana-appindicator
    libayatana-indicator
    libdbusmenu-gtk3
    libdrm
    libepoxy
    libgbm
    libGL
    libpulseaudio
    libsoup_3
    libva
    libxcb
    lz4
    pango
    stdenv.cc.cc.lib
    wayland
    webkitgtk_4_1
    libx11
    xz
    zlib
  ];

  # 隔离主程序与 operit-linux-ui 两套独立的 lib/，在 postFixup 中分别修补；
  # 禁止 wrapGAppsHook3 自动扫描 libexec（否则会改名 operit2-cli 破坏 .runtime 查找）。
  dontAutoPatchelf = true;
  dontWrapGApps = true;
  autoPatchelfFlags = [ "--preserve-origin" ];
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    local appDir="$out/libexec/operit2-desktop"
    mkdir -p "$appDir" "$out/bin" "$out/share"
    cp -a operit2 operit2-cli operit2-cli.runtime operit-core operit-core.runtime \
      lib data operit-linux-ui "$appDir/"
    # RC2 归档随附的 lib/fvp-codecs 为 Debian/Ubuntu 私有库集合（含 glib/cairo/libstdc++），
    # 会被 autoPatchelf 递归劫持并污染主程序 RPATH 引发 ABI 冲突；NixOS 已有精确匹配的
    # nixpkgs ffmpeg_6-headless + libva，移除冗余目录可同时避免冲突并省去约 139 MiB 闭包。
    rm -rf "$appDir/lib/fvp-codecs"
    # 部分预编译归档未附带 share/icons，回退到内置 1024x1024 图标保持桌面入口图标正常。
    if [ -d share/icons ]; then
      cp -a share/icons "$out/share/icons"
    else
      install -Dm644 data/flutter_assets/assets/images/operit_avatar.png \
        "$out/share/icons/hicolor/1024x1024/apps/operit2.png"
    fi

    runHook postInstall
  '';

  postFixup = ''
    local appDir="$out/libexec/operit2-desktop"

    # 第一段：主程序、launcher 与插件共用 $appDir/lib 和 nixpkgs 运行库。
    (
      addAutoPatchelfSearchPath "$appDir/lib"
      autoPatchelf -- \
        "$appDir/operit2" \
        "$appDir/operit2-cli" \
        "$appDir/operit-core" \
        "$appDir/lib"
    )

    # 第二段：operit-linux-ui 保持只使用自带私有 lib/ 与 Nix glibc，避免与主程序 GTK/GStreamer 混用。
    (
      autoPatchelfLibs=()
      addAutoPatchelfSearchPath "$appDir/operit-linux-ui/lib"
      autoPatchelf -- "$appDir/operit-linux-ui"
    )

    # 在 gappsWrapperArgsHook 填好 gappsWrapperArgs 后，为唯一入口生成单层 wrapper。
    # gappsWrapperArgs 已自动为 buildInputs 中的 gst_all_1.* 注入正确的 GST_PLUGIN_SYSTEM_PATH_1_0。
    makeWrapper "$appDir/operit2" "$out/bin/operit2-desktop" \
      "''${gappsWrapperArgs[@]}" \
      --prefix PATH : "${lib.makeBinPath runtimeTools}" \
      --set GST_PLUGIN_SCANNER "${gst_all_1.gstreamer}/libexec/gstreamer-1.0/gst-plugin-scanner"

    # 为仅安装桌面版的用户暴露随包附带的 CLI（命名避开 operit2-cli 的 operit2/operit 防冲突）；
    # 使用 makeWrapper 而非符号链接，确保 /proc/self/exe 指向 $appDir/operit2-cli 以定位 .runtime。
    makeWrapper "$appDir/operit2-cli" "$out/bin/operit2-desktop-cli" \
      --prefix PATH : "${lib.makeBinPath runtimeTools}"
  '';

  desktopItems = [
    (makeDesktopItem {
      name = "operit2-desktop";
      exec = "operit2-desktop %U";
      icon = "operit2";
      desktopName = "Operit2";
      genericName = "Personal Agent";
      comment = "Cross-device personal agent runtime";
      categories = [
        "Utility"
        "Development"
      ];
      startupWMClass = "com.ai.assistance.operit2";
      mimeTypes = [ "x-scheme-handler/operit2" ];
      terminal = false;
    })
  ];

  meta = source.meta // {
    description = "Operit2 AI Agent 桌面客户端（Flutter GUI）";
    mainProgram = "operit2-desktop";
    platforms = source.platformsFor "app";
  };
}
