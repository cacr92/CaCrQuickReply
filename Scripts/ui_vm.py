"""在共享 macOS 测试机中执行 CaCrQuickReply 的 XCUITest。"""

import argparse
import hashlib
import json
import os
import re
import runpy
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

# The launcher uses isolated Python mode. Import only the adjacent VM driver.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import macos_test_vm as vm
import ui_keyboard

PROJECT = "cacrquickreply"
TEST_SOURCE = Path("UITests/Tests/QuickReplyUITests.swift")


def build_inputs():
    def inventory():
        paths = [Path(name) for name in (
            "Package.swift", "Package.resolved", "UITests/project.yml", "UITests/UITestApp-Info.plist",
            "Scripts/ui-test-build.sh", "Scripts/check-ui-dependencies.rb", "Scripts/check-ui-diagnostics.sh",
            "Scripts/ui_packages.py", "Scripts/ui-test-guest.sh", "Scripts/setup-signing.sh", "Scripts/ui-results.py",
        )]
        for folder in ("Sources", "UITests/Tests", "UITests/Support"):
            paths.extend(Path(folder).rglob("*.swift"))
        stamps = {}
        for path in sorted(paths):
            if (not path.is_file() or path.resolve() != path.absolute()
                    or any(c in str(path) for c in "\r\n\\")):
                raise RuntimeError(f"无效的界面构建输入 {path}")
            stat = path.stat()
            stamps[path] = (stat.st_ino, stat.st_size, stat.st_mtime_ns)
        return stamps

    before = inventory()
    files = {path: path.read_bytes() for path in before}
    if inventory() != before or TEST_SOURCE not in files:
        raise RuntimeError("读取期间界面构建输入发生变化或测试文件缺失，未排队。")
    return files


def freeze_sources(root, files):
    with (root / "source.sha256").open("w") as manifest:
        for path, content in files.items():
            target = root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content)
            if path.suffix == ".sh":
                target.chmod(0o700)
            manifest.write(f"{hashlib.sha256(content).hexdigest()}  {path}\n")


def select_tests(requested, source):
    target = "QuickReplyUITests/QuickReplyUITests/"
    names = re.findall(r"^\s*func (test\w+)\s*\(\s*\)", source, re.M)
    if not names or len(set(names)) != len(names):
        sys.exit("无法确定完整 UI 测试清单。")
    selected = []
    for value in requested or names:
        method = value.split("/")[-1]
        if method not in names or value not in (method, "QuickReplyUITests/" + method, target + method):
            sys.exit("未知 UI 测试：" + value)
        if target + method not in selected:
            selected.append(target + method)
    return selected


def snapshot(archive, package):
    # Only immutable runtime inputs leave the host. Verify every member before queueing.
    names = {"tests.tgz", "Scripts/ui-test-guest.sh", "Scripts/setup-signing.sh", "Scripts/ui-results.py"}
    manifest = package / "tests.sha256"
    lines = manifest.read_text().splitlines()
    with tarfile.open(archive, "w", dereference=True) as stream:
        for line in lines:
            digest, _, name = line.partition("  ")
            if name not in names:
                raise RuntimeError("验收包清单校验失败。")
            names.remove(name)
            item = package / name
            if not item.is_file() or item.resolve() != item.absolute():
                raise RuntimeError("验收包路径校验失败。")
            actual = hashlib.sha256()
            with item.open("rb") as source:
                for chunk in iter(lambda: source.read(1024 * 1024), b""):
                    actual.update(chunk)
            if digest != actual.hexdigest():
                raise RuntimeError("验收包摘要校验失败。")
            stream.add(item, arcname=name, recursive=False)
        if names or manifest.is_symlink():
            raise RuntimeError("验收包清单校验失败。")
        stream.add(manifest, arcname="tests.sha256", recursive=False)


def job_runner():
    # The shared installation also coordinates host builds and maintenance across checkouts.
    command = Path.home() / ".local/bin/macos-test-vm"
    if not command.exists():
        return vm.run_job
    shared = runpy.run_path(str(command))
    if (shared.get("HOME") != vm.HOME or not callable(shared.get("vm_for_project"))
            or shared["vm_for_project"](PROJECT) != vm.vm_for_project(PROJECT)
            or not callable(shared.get("run_job"))):
        raise RuntimeError("共享测试机调度器与项目配置不一致。")
    return shared["run_job"]


def execute(filters):
    files = build_inputs()
    selected = select_tests(filters, files[TEST_SOURCE].decode())
    # The keyboard helper may exec a different interpreter. Create the directory only afterwards.
    keyboard = ui_keyboard.for_tests(selected, vm.HOME)
    if subprocess.run(["cacr-build", "active"]).returncode == 0:
        raise RuntimeError("请先释放宿主机构建锁，再提交虚拟机验收。")
    results = os.environ.get("QUICKREPLY_UI_RESULTS")
    scratch = Path(results).resolve().parent if results else Path("/Volumes/data/CaCrBuild/tmp")
    if results:
        scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="quickreply-ui-", dir=scratch) as tmp:
        root = Path(tmp).resolve()
        freeze_sources(root, files)
        return build_and_run(root, selected, filters, keyboard)


def build_and_run(root, selected, filters, keyboard):
    # Keep the checkout as the scheduler's cwd so it owns the correct Swift build cache.
    package = Path(subprocess.check_output(
        ["cacr-build", "run", "--wait", "10800", "--", str(root / "Scripts/ui-test-build.sh")], text=True).strip())
    if not package.is_absolute() or package.resolve() != package:
        raise RuntimeError("构建没有返回有效的验收包。")
    out = vm.output_folder(os.environ.get("QUICKREPLY_UI_RESULTS") or package.parent / "reports")
    (out / "expected.json").write_text(json.dumps(selected, indent=2))
    shutil.copyfile(root / "source.sha256", out / "host-source.sha256")
    for name in ("build.json", "build-log.json"):
        shutil.copyfile(package.parent / name, out / name)
    allowed = re.compile(r"(?:guest\.log|tests\.json|"
                         r"(?:run-[12]\.log|console-[12]\.log|attempt-[12]\.json|tests-[12]\.xcresult|failures-[12]))")
    try:
        submit = job_runner()
        code = submit(PROJECT, out, lambda archive: snapshot(archive, package),
                      "Scripts/ui-test-guest.sh", selected if filters else [], allowed, console=keyboard)
    except (OSError, RuntimeError, tarfile.TarError, subprocess.SubprocessError) as error:
        print("隔离运行失败", error, "不会在宿主机运行 XCUITest。", file=sys.stderr)
        code = 1
    return subprocess.run([sys.executable, "-IB", root / "Scripts/ui-results.py", out, str(code)]).returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--setup", action="store_true", help="安装固定版本的 Tart 和 macOS 测试镜像")
    group.add_argument("--list", action="store_true", help="仅列出匹配用例")
    parser.add_argument("cases", nargs="*")
    args = parser.parse_args()
    if args.list:
        print(*select_tests(args.cases, TEST_SOURCE.read_text()), sep="\n")
        return
    if args.setup:
        if args.cases:
            parser.error("--setup 不接受测试用例")
        runner = vm.vm_for_project(PROJECT)
        vm.vm_directory(runner)
        subprocess.run(["cacr-build", "run", "--", sys.executable, "-I",
                        str(Path(ui_keyboard.__file__).resolve()), "--setup"], check=True)
        with vm.queue(runner):
            vm.setup(runner)
        return 0
    return execute(args.cases)


if __name__ == "__main__":
    vm.cli(main)
