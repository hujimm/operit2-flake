#!/usr/bin/env python3
"""更新 Operit2 预编译 Linux 归档的 version / filename / url / hash（pkgs/source.nix）。

支持两种模式：
  1. 本地归档模式（作者提供尚未公开的测试/预览包时）：
     python3 pkgs/update.py --cli path/to/operit2-cli-linux-x86_64-X.tar.gz \
                            --app path/to/operit2-app-linux-x86_64-X.tar.gz

  2. 远端 GitHub Release 模式（上游发布包含 Linux 归档的 Release 时）：
     python3 pkgs/update.py --tag v2.0.0-preview.52

依赖：nix（本地模式）；gh + nix（远端模式）。
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

DEFAULT_REPO = "AAswordman/Operit2"
REPO_ROOT = Path(__file__).resolve().parent.parent
SOURCE_NIX = REPO_ROOT / "pkgs" / "source.nix"

VERSION_RE = re.compile(r"operit2-(?:cli|app)-linux-(?:x86_64|aarch64)-(.+)\.tar\.gz$")


def run(command: list[str]) -> str:
    completed = subprocess.run(command, check=True, text=True, capture_output=True)
    return completed.stdout.strip()


def infer_version(filename: str) -> str:
    match = VERSION_RE.match(filename)
    if match is None:
        raise SystemExit(f"无法从文件名推断版本号（请传 --version）：{filename}")
    return match.group(1)


def update_asset_block(
    text: str,
    kind: str,
    system: str,
    *,
    filename: str,
    url: str | None,
    sri_hash: str,
) -> str:
    url_expr = f'"{url}"' if url is not None else "null"
    pattern = re.compile(
        rf'({re.escape(kind)}\s*=\s*\{{\s*{re.escape(system)}\s*=\s*\{{)'
        r'.*?(\};)',
        re.DOTALL,
    )
    replacement = (
        rf'\1\n        filename = "{filename}";\n'
        rf'        url = {url_expr};\n'
        rf'        hash = "{sri_hash}";\n      \2'
    )
    updated, count = pattern.subn(replacement, text, count=1)
    if count != 1:
        raise SystemExit(f"pkgs/source.nix 里找不到 {kind}.{system} 条目")
    return updated


def update_version(text: str, version: str) -> str:
    updated, count = re.subn(
        r'version = "[^"]+";',
        f'version = "{version}";',
        text,
        count=1,
    )
    if count != 1:
        raise SystemExit("pkgs/source.nix 里找不到 version = ...;")
    return updated


def handle_local(args: argparse.Namespace) -> None:
    if not args.cli and not args.app:
        raise SystemExit("本地模式至少需要提供 --cli 或 --app 之一")

    text = SOURCE_NIX.read_text(encoding="utf-8")
    version = args.version

    for kind, raw_path in (("cli", args.cli), ("app", args.app)):
        if raw_path is None:
            continue
        path = Path(raw_path).resolve()
        if not path.is_file():
            raise SystemExit(f"文件不存在：{path}")
        if version is None:
            version = infer_version(path.name)
        store_path = run(["nix", "store", "add-file", str(path)])
        sri_hash = run(["nix", "hash", "file", "--sri", str(path)])
        print(f"{kind}: {path.name}")
        print(f"  store: {store_path}")
        print(f"  hash:  {sri_hash}")
        text = update_asset_block(
            text,
            kind,
            "x86_64-linux",
            filename=path.name,
            url=None,
            sri_hash=sri_hash,
        )

    assert version is not None
    text = update_version(text, version)
    SOURCE_NIX.write_text(text, encoding="utf-8")
    print(f"\n已更新 {SOURCE_NIX.relative_to(REPO_ROOT)}（version = {version}）")


def handle_release(args: argparse.Namespace) -> None:
    raw = run(
        [
            "gh",
            "release",
            "view",
            args.tag,
            "-R",
            args.repo,
            "--json",
            "tagName,assets",
        ]
    )
    data = json.loads(raw)
    assets = data.get("assets", [])

    def find_asset(prefix: str) -> dict:
        for asset in assets:
            name = asset.get("name", "")
            if name.startswith(prefix) and name.endswith(".tar.gz"):
                return asset
        raise SystemExit(f"Release {args.tag} 缺少 {prefix}*.tar.gz 资产")

    cli_asset = find_asset("operit2-cli-linux-x86_64-")
    app_asset = find_asset("operit2-app-linux-x86_64-")

    version = args.version or infer_version(cli_asset["name"])
    text = SOURCE_NIX.read_text(encoding="utf-8")

    for kind, asset in (("cli", cli_asset), ("app", app_asset)):
        digest = asset.get("digest") or ""
        if not digest.startswith("sha256:"):
            raise SystemExit(f"Release 资产 {asset['name']} 缺少 sha256 digest")
        hex_digest = digest.removeprefix("sha256:")
        sri_hash = run(["nix", "hash", "convert", "--hash-algo", "sha256", "--to", "sri", hex_digest])
        url = asset["url"]
        print(f"{kind}: {asset['name']}")
        print(f"  url:  {url}")
        print(f"  hash: {sri_hash}")
        text = update_asset_block(
            text,
            kind,
            "x86_64-linux",
            filename=asset["name"],
            url=url,
            sri_hash=sri_hash,
        )

    text = update_version(text, version)
    SOURCE_NIX.write_text(text, encoding="utf-8")
    print(f"\n已更新 {SOURCE_NIX.relative_to(REPO_ROOT)}（version = {version}）")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", help="本地 operit2-cli-linux-x86_64-*.tar.gz 路径")
    parser.add_argument("--app", help="本地 operit2-app-linux-x86_64-*.tar.gz 路径")
    parser.add_argument("--tag", help="从 GitHub Release tag 拉取 Linux 归档")
    parser.add_argument("--repo", default=DEFAULT_REPO, help=f"GitHub 仓库（默认 {DEFAULT_REPO}）")
    parser.add_argument("--version", help="显式指定版本号（默认从文件名推断）")
    args = parser.parse_args()

    if args.tag and (args.cli or args.app):
        raise SystemExit("--tag 与 --cli/--app 不能混用")
    if not args.tag and not args.cli and not args.app:
        parser.print_help()
        return 2

    if args.tag:
        handle_release(args)
    else:
        handle_local(args)

    print("接着自查：nix build .#operit2-cli && nix build .#operit2-desktop && nix flake check")
    return 0


if __name__ == "__main__":
    sys.exit(main())
