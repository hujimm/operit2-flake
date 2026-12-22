{
  stdenvNoCC,
  callPackage,
}:
# 独立无状态传输层中继与 STUN/ICE 协调服务（直接打包上游预编译 musl 静态二进制）。
let
  source = callPackage ./source.nix { };
in
stdenvNoCC.mkDerivation {
  pname = "operit2-relay";
  version = source.versionFor "relay" stdenvNoCC.hostPlatform.system;

  src = source.getAsset "relay" stdenvNoCC.hostPlatform.system;
  sourceRoot = ".";

  # 上游产物为静态链接 musl 可执行文件，无需 patchelf 或 strip。
  dontConfigure = true;
  dontBuild = true;
  dontPatchELF = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 operit-relay "$out/bin/operit-relay"
    runHook postInstall
  '';

  meta = source.meta // {
    description = "Operit2 独立无状态传输中继与 STUN/ICE 协调服务";
    mainProgram = "operit-relay";
    platforms = source.platformsFor "relay";
  };
}
