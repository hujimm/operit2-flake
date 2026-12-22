{
  lib,
  stdenv,
  autoPatchelfHook,
  callPackage,
  makeWrapper,
  coreutils,
  bash,
  iproute2,
  inetutils,
  procps,
  xdg-utils,
  nodejs,
  python3,
  # 精简无头服务端节点（Relay）不执行 Agent 脚本或浏览器打开，可关掉脚本运行时以省下约 200+ MiB 闭包。
  withScriptingRuntimes ? true,
}:
# CLI / TUI，同时也是可常驻的无界面 Link 节点（直接打包上游预编译 Linux 归档）。
let
  source = callPackage ./source.nix { };

  # 运行时由 `hosts/linux` 直接调用的外部命令。写进 wrapper 的 PATH 后由 $out 引用，
  # 不必写进 buildInputs。
  runtimeTools = [
    coreutils
    bash
    iproute2
    inetutils
    procps
  ]
  ++ lib.optionals withScriptingRuntimes [
    xdg-utils
    nodejs
    python3
  ];
in
stdenv.mkDerivation {
  pname = if withScriptingRuntimes then "operit2-cli" else "operit2-cli-headless";
  inherit (source) version;

  src = source.getAsset "cli" stdenv.hostPlatform.system;
  sourceRoot = ".";

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];

  # RC2 起 operit2 本体为 Debian 12/glibc 动态可执行文件，其 libstdc++.so.6/libgcc_s.so.1 与
  # operit-linux-ui-provider 的私有依赖均由随包 operit-linux-ui/lib 提供，仅需保留 $ORIGIN RPATH
  # 与 glibc 动态链接修补，无需额外 buildInputs。
  autoPatchelfFlags = [ "--preserve-origin" ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    # 保持 operit2 与 operit-linux-ui/ 同级，满足 ui_provider.rs 的 current_exe().parent() 查找约定。
    install -Dm755 operit2 "$out/libexec/operit2/operit2"
    cp -a operit-linux-ui "$out/libexec/operit2/operit-linux-ui"

    mkdir -p "$out/bin"
    makeWrapper "$out/libexec/operit2/operit2" "$out/bin/operit2" \
      --prefix PATH : "${lib.makeBinPath runtimeTools}"
    ln -s operit2 "$out/bin/operit"

    runHook postInstall
  '';

  preFixup = ''
    addAutoPatchelfSearchPath "$out/libexec/operit2/operit-linux-ui/lib"
  '';

  meta = source.meta // {
    description = "Operit2 Agent CLI / TUI 与无界面 Link 节点";
    mainProgram = "operit2";
    platforms = source.platformsFor "cli";
  };
}
