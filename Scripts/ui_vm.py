"""在共享 macOS 测试机中执行 CaCrQuickReply 的 XCUITest。"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

# The launcher uses isolated Python mode. Import only the adjacent VM driver.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import macos_test_vm as vm
import ui_keyboard


def select_tests(requested):
    target = "QuickReplyUITests/QuickReplyUITests/"
    source = Path("UITests/Tests/QuickReplyUITests.swift").read_text()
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


def snapshot(archive):
    # Copy only source inputs, including uncommitted files. Never share a checkout,
    # its .git directory, the host keychain, or a writable host directory.
    paths = [Path(name) for name in ("Package.swift", "Package.resolved", "Scripts/check-ui-dependencies.rb",
             "UITests/project.yml",
             "UITests/UITestApp-Info.plist", "Scripts/ui-test-guest.sh", "Scripts/setup-signing.sh")]
    for directory in ("Sources", "UITests/Tests", "UITests/Support"):
        paths.extend(sorted(Path(directory).rglob("*.swift")))
    executable = os.environ.get("XCODEGEN") or shutil.which("xcodegen")
    if not executable:
        executable = Path.home() / ".local/tools/XcodeGen/.build/release/xcodegen"
    if not os.access(executable, os.X_OK):
        raise RuntimeError("缺少 XcodeGen。")
    binary = Path(executable).resolve()
    # XcodeGen needs its bundled settings to produce a valid UI runner module.
    presets = binary.parent.parent / "share/xcodegen/SettingPresets"
    if not presets.is_dir():
        presets = binary.parent.parent.parent / "SettingPresets"
    if not all((presets / name).is_file() for name in ("base.yml", "Products/bundle.ui-testing.yml")):
        raise RuntimeError("缺少 XcodeGen 的 SettingPresets 配置。")
    with tarfile.open(archive, "w", dereference=True) as package:
        for path in paths:
            if not path.is_file() or path.resolve() != path.absolute():
                raise RuntimeError("输入缺失或包含符号链接：" + str(path))
            package.add(path)
        package.add(binary, "tools/bin/xcodegen", recursive=False)
        for path in sorted(presets.rglob("*.yml")):
            if not path.is_file() or path.resolve() != path.absolute():
                raise RuntimeError("XcodeGen 配置无效：" + str(path))
            package.add(path, "tools/share/xcodegen/" + str(path.relative_to(presets.parent)))


def execute(selected, filters, keyboard):
    out = vm.output_folder(os.environ.get("QUICKREPLY_UI_RESULTS") or ".build/ui-tests")
    (out / "expected.json").write_text(json.dumps(selected, indent=2))
    allowed = re.compile(r"(?:guest\.log|tests\.json|build(?:-log)?\.json|build\.xcresult|"
                         r"(?:run-[12]\.log|console-[12]\.log|attempt-[12]\.json|tests-[12]\.xcresult|failures-[12]))")
    try:
        code = vm.run_job("cacrquickreply", out, snapshot, "Scripts/ui-test-guest.sh",
                          selected if filters else [], allowed, console=keyboard)
    except (OSError, RuntimeError, tarfile.TarError, subprocess.SubprocessError) as error:
        print("隔离运行失败", error, "不会在宿主机运行 XCUITest。", file=sys.stderr)
        code = 1
    return subprocess.run([sys.executable, "-I", "Scripts/ui-results.py", out, str(code)]).returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--setup", action="store_true", help="安装固定版本的 Tart 和 macOS 测试镜像")
    group.add_argument("--list", action="store_true", help="仅列出匹配用例")
    parser.add_argument("cases", nargs="*")
    args = parser.parse_args()
    selected = select_tests(args.cases)
    if args.list:
        print(*selected, sep="\n")
        return
    if args.setup:
        if args.cases:
            parser.error("--setup 不接受测试用例")
        with vm.queue():
            ui_keyboard.setup(vm.HOME)
            vm.setup()
        return 0
    return execute(selected, args.cases, ui_keyboard.for_tests(selected, vm.HOME))


if __name__ == "__main__":
    vm.cli(main)
