{
  fetchurl,
  requireFile,
  lib,
}:
# 唯一的上游版本锁定点：预编译 Linux CLI 与桌面端归档。
# 升级使用 `python3 pkgs/update.py`（支持本地 `--cli`/`--app` 或远端 `--tag`）。
let
  version = "2.0.0-preview.50";

  # 若 url 非空则直接 fetchurl；若为 null（例如尚未挂到公开 Release 的私有/测试归档），
  # 改用 requireFile 并提示用户执行 `nix store add-file`。
  fetchAsset =
    {
      filename,
      url ? null,
      hash,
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

  assets = {
    cli = {
      x86_64-linux = {
        filename = "operit2-cli-linux-x86_64-2.0.0-preview.50.tar.gz";
        url = null;
        hash = "sha256-2xAiyy3IkLYfNF1c/qiuGBbZp+PD8KXJ4KPtbkdDMcY=";
      };
    };
    app = {
      x86_64-linux = {
        filename = "operit2-app-linux-x86_64-2.0.0-preview.50.tar.gz";
        url = null;
        hash = "sha256-YBgQdAQ/UzLU56A+NhO/2vi6Mu9sWd0FOzDElXU7z9I=";
      };
    };
  };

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

  # 仅当所有公开下载 URL 都已就位时，CI 才能无干预执行完整包构建检查。
  hasRemoteUrl =
    let
      allEntries = lib.concatMap builtins.attrValues (builtins.attrValues assets);
    in
    builtins.all (entry: entry.url != null) allEntries;

  meta = {
    homepage = "https://github.com/AAswordman/Operit2";
    license = lib.licenses.agpl3Only;
    platforms = [ "x86_64-linux" ];
  };
}
