{
  fetchurl,
  requireFile,
  lib,
}:
# 上游预编译 Linux 归档获取逻辑；版本、文件名、URL 与哈希见同目录 `sources.json`。
let
  data = builtins.fromJSON (builtins.readFile ./sources.json);
  inherit (data) version assets;

  # 若 url 非空则直接 fetchurl；若为 null（例如本地试构建阶段），
  # 改用 requireFile 并覆写 AGPL-3.0 许可（requireFile 默认标记 unfree 会阻塞未开 allowUnfree 的求值）。
  fetchAsset =
    {
      filename,
      url ? null,
      hash,
      ...
    }:
    if url != null then
      fetchurl {
        name = filename;
        inherit url hash;
      }
    else
      (requireFile {
        name = filename;
        inherit hash;
        message = ''
          Operit2 预编译归档 `${filename}` 尚未添加到 Nix store。
          请先获取该归档并执行：
            nix store add-file /path/to/${filename}
        '';
      }).overrideAttrs
        (_: {
          meta.license = lib.licenses.agpl3Only;
        });

  getAsset =
    kind: system:
    let
      entry =
        assets.${kind}.${system} or (throw "operit2 ${kind} does not declare prebuilt asset for ${system}");
    in
    fetchAsset entry;
in
{
  inherit
    version
    assets
    getAsset
    ;

  platformsFor = kind: builtins.attrNames assets.${kind};

  versionFor = kind: system: assets.${kind}.${system}.version or version;

  # 仅当所有公开下载 URL 都已就位时，CI 才能无干预执行完整包构建检查。
  hasRemoteUrl =
    let
      allEntries = lib.concatMap builtins.attrValues (builtins.attrValues assets);
    in
    builtins.all (entry: entry.url != null) allEntries;

  meta = {
    homepage = "https://github.com/AAswordman/Operit2";
    license = lib.licenses.agpl3Only;
  };
}
