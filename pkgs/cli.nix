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
    xdg-utils
    nodejs
    python3
  ];
in
stdenv.mkDerivation {
  pname = "operit2-cli";
  inherit (source) version;

  src = source.getAsset "cli" stdenv.hostPlatform.system;
  sourceRoot = ".";

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];

  # operit-linux-ui-provider 依赖随包分发的私有库，保留其 $ORIGIN 相对 RPATH。
  autoPatchelfFlags = [ "--preserve-origin" ];

  # operit2-cli 本体为 static-pie，operit-linux-ui-provider 的依赖全在其私有 lib/ 中，
  # 仅需让 autoPatchelf 收录标准 C/数学库所在路径并保留其私有库搜索路径。
  buildInputs = [ stdenv.cc.cc.lib ];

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
  };
}
