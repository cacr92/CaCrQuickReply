"""为当前工作树的 Xcode 验收构建复用 SwiftPM 已校验的公开依赖。"""
import hashlib
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path


def seed_repositories(source, target, pins):
    if not source.is_dir():
        return
    target.mkdir(parents=True, exist_ok=True)
    by_name = {pin["identity"]: pin for pin in pins}
    for repo in source.iterdir():
        dest = target / repo.name
        if dest.exists() or repo.is_symlink() or not repo.is_dir():
            continue
        pin = by_name.get(repo.name.rpartition("-")[0].lower())
        if not pin or not re.fullmatch(r"https://github\.com/[\w.-]+/[\w.-]+", pin["location"]):
            continue
        revision = pin["state"].get("revision", "")
        if not re.fullmatch("[a-f0-9]{40}", revision):
            continue
        try:
            url = subprocess.check_output(["git", "-C", repo, "remote", "get-url", "origin"], text=True)
        except subprocess.CalledProcessError:
            continue
        if url.strip().removesuffix(".git") != pin["location"].removesuffix(".git"):
            continue
        if subprocess.run(["git", "-C", repo, "cat-file", "-e", revision + "^{commit}"],
                          stderr=subprocess.DEVNULL).returncode:
            continue
        # 只复制 Git 对象和引用。让 Xcode 按原始地址和 Package.resolved 解析版本。
        with tempfile.TemporaryDirectory(dir=target) as tmp:
            copy = Path(tmp) / "mirror"
            subprocess.run(["git", "clone", "--quiet", "--mirror", "--no-hardlinks", repo, copy], check=True)
            subprocess.run(["git", "-C", copy, "remote", "set-url", "origin", pin["location"]], check=True)
            copy.rename(dest)


def seed_sparkle(source, ui, pins):
    """SwiftPM 在源码仓库外缓存二进制。仅复用锁定提交清单认可的 Sparkle 包。"""
    origin = "https://github.com/sparkle-project/Sparkle"
    pin = next((p for p in pins if p["identity"] == "sparkle" and
                p["location"].removesuffix(".git") == origin), None)
    if not pin:
        return
    version = pin["state"].get("version", "")
    revision = pin["state"].get("revision", "")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or not re.fullmatch("[a-f0-9]{40}", revision):
        return
    url = f"{origin}/releases/download/{version}/Sparkle-for-Swift-Package-Manager.zip"
    name = re.sub("[^A-Za-z0-9]", "_", url)
    cached, dest = source / name, ui / "artifacts" / name
    if dest.exists() or cached.is_symlink() or not cached.is_file():
        return
    for repo in (ui / "SourcePackages/repositories").glob("Sparkle-*"):
        if repo.is_symlink() or not repo.is_dir():
            continue
        try:
            manifest = subprocess.check_output(["git", "-C", repo, "show", revision + ":Package.swift"],
                                               text=True, stderr=subprocess.DEVNULL)
        except subprocess.CalledProcessError:
            continue
        checksum = re.search(r'(?m)^let checksum = "([0-9a-f]{64})"$', manifest)
        if not checksum:
            continue
        dest.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
            copy = Path(tmp) / name
            digest = hashlib.sha256()
            with cached.open("rb") as src, copy.open("xb") as out:
                for block in iter(lambda: src.read(1024 * 1024), b""):
                    digest.update(block)
                    out.write(block)
            if digest.hexdigest() == checksum[1]:
                copy.rename(dest)
        return


if __name__ == "__main__":
    subprocess.run(["cacr-build", "active"], check=True)
    directory = Path(os.environ["CARGO_TARGET_DIR"]).parent
    ui = directory / "QuickReplyUI"
    pins = json.loads(Path("Package.resolved").read_text())["pins"]
    scratch = Path(os.environ.get("CACR_SWIFT_SCRATCH") or directory / "swift-tests")
    cache = Path(os.environ.get("CACR_SWIFT_PACKAGE_CACHE") or Path.home() / "Library/Caches/org.swift.swiftpm")
    seed_repositories(scratch / "repositories", ui / "SourcePackages/repositories", pins)
    seed_sparkle(cache / "artifacts", ui, pins)
