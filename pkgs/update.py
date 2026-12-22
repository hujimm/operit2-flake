#!/usr/bin/env python3
"""更新 Operit2 预编译 Linux 归档清单（pkgs/sources.json）。

推荐通过 flake app 一站式执行（自动接续构建与 nix flake check）：
  1. 公开发布模式（正式版前由维护者托管在本仓库 GitHub Releases 分发）：
     nix run .#update -- --cli <cli.tar.gz> --app <app.tar.gz> --relay <relay.tar.gz> --publish

  2. 本地试构建模式（仅在本机 pre-flight 验证，不发布、不推送）：
     nix run .#update -- --cli <cli.tar.gz> --app <app.tar.gz> --relay <relay.tar.gz>

  3. 上游官方 Release 模式（上游发布包含 Linux 归档的官方 Release 时）：
     nix run .#update -- --tag v2.0.0

也可单独调用 `python3 pkgs/update.py ...` 仅更新清单，再自行验收。
依赖：nix（本地模式）；gh + nix（公开发布 / 上游 Release 模式）。
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

UPSTREAM_REPO = "AAswordman/Operit2"
RELEASE_REPO = "hujimm/operit2-flake"
SYSTEM = "x86_64-linux"
REQUIRED_KINDS = ("cli", "app", "relay")

VERSION_RE = re.compile(r"operit2-(?:cli|app|relay)-linux-(?:x86_64|aarch64)-(.+)\.tar\.gz$")


def find_repo_root() -> Path:
    completed = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        text=True,
        capture_output=True,
    )
    if completed.returncode != 0:
        raise SystemExit("请在 operit2-flake 仓库内运行")
    root = Path(completed.stdout.strip())
    if not (root / "pkgs" / "sources.json").is_file():
        raise SystemExit("请在 operit2-flake 仓库内运行")
    return root


def run(command: list[str]) -> str:
    completed = subprocess.run(command, check=True, text=True, capture_output=True)
    return completed.stdout.strip()


def infer_version(filename: str) -> str:
    match = VERSION_RE.match(filename)
    if match is None:
        raise SystemExit(f"无法从文件名推断版本号（请传 --version）：{filename}")
    return match.group(1)


def load_sources(sources_json: Path) -> dict:
    return json.loads(sources_json.read_text(encoding="utf-8"))


def save_sources(sources_json: Path, data: dict) -> None:
    sources_json.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def resolve_local_archives(args: argparse.Namespace) -> tuple[dict[str, Path], str]:
    archives: dict[str, Path] = {}
    inferred_versions: dict[str, str] = {}

    for kind, raw_path in (("cli", args.cli), ("app", args.app), ("relay", args.relay)):
        if raw_path is None:
            continue
        path = Path(raw_path).resolve()
        if not path.is_file():
            raise SystemExit(f"文件不存在：{path}")
        archives[kind] = path
        if args.version is None:
            inferred_versions[kind] = infer_version(path.name)

    if not archives:
        raise SystemExit("本地/发布模式至少需要提供 --cli、--app 或 --relay 之一")

    if args.version is not None:
        version = args.version
    else:
        unique = set(inferred_versions.values())
        if len(unique) != 1:
            detail = ", ".join(f"{k}={v}" for k, v in inferred_versions.items())
            raise SystemExit(f"--cli 与 --app 版本不一致（{detail}），请检查归档或显式传 --version")
        version = next(iter(unique))

    return archives, version


def convert_github_sha256_to_sri(digest: str) -> str:
    if not digest.startswith("sha256:"):
        raise SystemExit(f"Release 资产缺少 sha256 digest：{digest!r}")
    hex_digest = digest.removeprefix("sha256:")
    return run(["nix", "hash", "convert", "--hash-algo", "sha256", "--to", "sri", hex_digest])


def ensure_release_and_upload(
    *,
    repo: str,
    tag: str,
    version: str,
    files: list[Path],
) -> list[dict]:
    exists = subprocess.run(
        ["gh", "release", "view", tag, "-R", repo],
        text=True,
        capture_output=True,
    )
    file_args = [str(p) for p in files]
    if exists.returncode == 0:
        run(["gh", "release", "upload", tag, *file_args, "-R", repo, "--clobber"])
    else:
        notes = (
            f"Upstream [AAswordman/Operit2](https://github.com/{UPSTREAM_REPO}) "
            f"`{version}` prebuilt Linux x86_64 archive mirror for `github:{repo}` "
            f"(AGPL-3.0; source code available in the upstream repository)."
        )
        cmd = [
            "gh",
            "release",
            "create",
            tag,
            *file_args,
            "-R",
            repo,
            "--title",
            tag,
            "--notes",
            notes,
        ]
        if "-" in version:
            cmd.append("--prerelease")
        run(cmd)

    raw = run(["gh", "release", "view", tag, "-R", repo, "--json", "assets"])
    return json.loads(raw).get("assets", [])


def handle_local_or_publish(args: argparse.Namespace, repo_root: Path) -> None:
    archives, version = resolve_local_archives(args)
    sources_json = repo_root / "pkgs" / "sources.json"
    data = load_sources(sources_json)

    if args.publish:
        for kind in REQUIRED_KINDS:
            if kind in archives:
                continue
            existing = data["assets"].get(kind, {}).get(SYSTEM)
            if data.get("version") != version or not existing or not existing.get("url"):
                missing = ", ".join(f"--{k}" for k in REQUIRED_KINDS if k not in archives)
                raise SystemExit(
                    f"--publish 到版本 {version} 缺少对应归档 URL，请补齐：{missing}"
                )

    local_hashes: dict[str, str] = {}

    for kind, path in archives.items():
        store_path = run(["nix", "store", "add-file", str(path)])
        sri_hash = run(["nix", "hash", "file", "--sri", str(path)])
        local_hashes[kind] = sri_hash
        print(f"{kind}: {path.name}")
        print(f"  store: {store_path}")
        print(f"  hash:  {sri_hash}")

    if args.publish:
        tag = f"v{version}"
        print(f"\n正在上传归档到 {args.release_repo} Release {tag} ...")
        uploaded_assets = ensure_release_and_upload(
            repo=args.release_repo,
            tag=tag,
            version=version,
            files=list(archives.values()),
        )
        by_name = {asset["name"]: asset for asset in uploaded_assets}

        for kind, path in archives.items():
            asset = by_name.get(path.name)
            if asset is None:
                raise SystemExit(f"Release {tag} 未找到已上传资产 {path.name}")
            remote_sri = convert_github_sha256_to_sri(asset.get("digest") or "")
            if remote_sri != local_hashes[kind]:
                raise SystemExit(
                    f"远端哈希校验失败（{path.name}）：local={local_hashes[kind]} remote={remote_sri}"
                )
            data["assets"].setdefault(kind, {})[SYSTEM] = {
                "filename": path.name,
                "url": asset["url"],
                "hash": remote_sri,
            }
            print(f"  published {kind}: {asset['url']}")
    else:
        for kind, path in archives.items():
            data["assets"].setdefault(kind, {})[SYSTEM] = {
                "filename": path.name,
                "url": None,
                "hash": local_hashes[kind],
            }

    data["version"] = version
    save_sources(sources_json, data)
    print(f"\n已更新 {sources_json.relative_to(repo_root)}（version = {version}）")


def handle_release(args: argparse.Namespace, repo_root: Path) -> None:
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
    release_assets = json.loads(raw).get("assets", [])

    def find_asset(prefix: str) -> dict | None:
        for asset in release_assets:
            name = asset.get("name", "")
            if name.startswith(prefix) and name.endswith(".tar.gz"):
                return asset
        return None

    arch_systems = (
        ("x86_64", "x86_64-linux"),
        ("aarch64", "aarch64-linux"),
    )
    discovered: dict[str, dict[str, dict]] = {kind: {} for kind in REQUIRED_KINDS}
    for kind in REQUIRED_KINDS:
        for arch, nix_system in arch_systems:
            asset = find_asset(f"operit2-{kind}-linux-{arch}-")
            if asset is not None:
                discovered[kind][nix_system] = asset

    for kind in ("cli", "app"):
        if SYSTEM not in discovered[kind]:
            raise SystemExit(f"Release {args.tag} 缺少 operit2-{kind}-linux-x86_64-*.tar.gz 资产")

    version = args.version or infer_version(discovered["cli"][SYSTEM]["name"])
    sources_json = repo_root / "pkgs" / "sources.json"
    data = load_sources(sources_json)
    old_version = data.get("version")

    new_assets: dict[str, dict[str, dict]] = {}
    for kind in REQUIRED_KINDS:
        if kind == "relay" and not discovered[kind]:
            existing_relay = data.get("assets", {}).get("relay", {})
            if not existing_relay:
                raise SystemExit(f"Release {args.tag} 缺少 operit2-relay 资产且本地清单无历史 relay 条目")
            preserved: dict[str, dict] = {}
            for nix_system, entry in existing_relay.items():
                entry_copy = dict(entry)
                if "version" not in entry_copy and old_version:
                    entry_copy["version"] = old_version
                preserved[nix_system] = entry_copy
                print(
                    f"relay ({nix_system}): 上游 {args.tag} 未附带，沿用 {entry_copy.get('version', '旧版')} 条目 "
                    f"({entry_copy['filename']})"
                )
            new_assets[kind] = preserved
            continue

        new_assets[kind] = {}
        for nix_system, asset in discovered[kind].items():
            sri_hash = convert_github_sha256_to_sri(asset.get("digest") or "")
            url = asset["url"]
            print(f"{kind} ({nix_system}): {asset['name']}")
            print(f"  url:  {url}")
            print(f"  hash: {sri_hash}")
            new_assets[kind][nix_system] = {
                "filename": asset["name"],
                "url": url,
                "hash": sri_hash,
            }

    data["assets"] = new_assets
    data["version"] = version
    save_sources(sources_json, data)
    print(f"\n已更新 {sources_json.relative_to(repo_root)}（version = {version}）")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", help="本地 operit2-cli-linux-x86_64-*.tar.gz 路径")
    parser.add_argument("--app", help="本地 operit2-app-linux-x86_64-*.tar.gz 路径")
    parser.add_argument("--relay", help="本地 operit2-relay-linux-x86_64-*.tar.gz 路径")
    parser.add_argument(
        "--publish",
        action="store_true",
        help=f"上传本地归档至 {RELEASE_REPO} GitHub Release 并写入公开 URL",
    )
    parser.add_argument(
        "--release-repo",
        default=RELEASE_REPO,
        help=f"发布预览归档的 GitHub 仓库（默认 {RELEASE_REPO}）",
    )
    parser.add_argument("--tag", help="从上游 GitHub Release tag 拉取 Linux 归档")
    parser.add_argument("--repo", default=UPSTREAM_REPO, help=f"上游 GitHub 仓库（默认 {UPSTREAM_REPO}）")
    parser.add_argument("--version", help="显式指定版本号（默认从文件名推断）")
    args = parser.parse_args()

    if args.tag and (args.cli or args.app or args.relay or args.publish):
        raise SystemExit("--tag 与 --cli/--app/--relay/--publish 不能混用")
    if not args.tag and not args.cli and not args.app and not args.relay:
        parser.print_help()
        return 2

    repo_root = find_repo_root()
    if args.tag:
        handle_release(args, repo_root)
    else:
        handle_local_or_publish(args, repo_root)

    return 0


if __name__ == "__main__":
    sys.exit(main())
