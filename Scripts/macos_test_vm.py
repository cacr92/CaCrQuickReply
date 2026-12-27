#!/usr/bin/python3 -I
"""在共享的后台 macOS 测试机中串行运行可信项目的测试脚本。"""

import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

HOME = Path(os.environ.get("MACOS_TEST_VM_HOME") or
            Path.home() / "Library/Application Support/macOS-TestVM").resolve()
TART = HOME / "tools/tart"
VM = "macos-test-runner"
BASE = "macos-xcode-27.3-base"
TART_ENV = dict(os.environ, TART_HOME=str(HOME / "tart"), TART_NO_AUTO_PRUNE="1")
RELEASE = "https://github.com/openai/tart/releases/download/2.43.0/tart.tar.gz"
CHECKSUM = "5816bc7d7c292bea1255a0f6a394d3765b07fe776ed899cf8e8de4459a2c1411"
# Golden Gate with Xcode 27.3. Pin the OCI manifest as well as the CLI.
IMAGE = ("ghcr.io/cirruslabs/macos-golden-gate-xcode@sha256:"
         "94b7a957fc748b3e0a8c70a13f51bd81500cd7114b08669525b50446275fc896")


def tart(*args, **kwargs):
    return subprocess.run([TART, *args], env=TART_ENV, **kwargs)


def require_stopped():
    if not TART.is_file():
        raise RuntimeError("未安装共享测试 Tart 工具。")
    result = tart("get", VM, "--format", "json", capture_output=True, timeout=20)
    if result.returncode:
        raise RuntimeError("共享测试虚拟机不可用：" + result.stderr.decode(errors="replace"))
    info = json.loads(result.stdout)
    if info.get("Running") is not False or str(info.get("State")).lower() != "stopped":
        raise RuntimeError("共享测试虚拟机已在运行或状态不明，拒绝接管其他桌面。")


def setup():
    if not TART.exists():
        (HOME / "tools").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=HOME) as tmp:
            archive = Path(tmp) / "tart.tar.gz"
            subprocess.run(["/usr/bin/curl", "--fail", "--location", "--proto", "=https",
                            "--retry", "3", "--max-time", "1800", RELEASE, "-o", archive], check=True)
            if hashlib.sha256(archive.read_bytes()).hexdigest() != CHECKSUM:
                raise RuntimeError("Tart 下载校验失败。")
            subprocess.run(["/usr/bin/tar", "-xf", archive, "-C", tmp], check=True)
            app = Path(tmp) / "tart.app"
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", app], check=True)
            app.rename(TART.parent / "tart.app")
            TART.symlink_to("tart.app/Contents/MacOS/tart")
    machines = tart("list", "--source", "local", "--quiet", capture_output=True,
                    text=True, check=True, timeout=30).stdout.splitlines()
    if VM not in machines:
        if BASE not in machines:
            tart("clone", IMAGE, BASE, "--concurrency", "8", check=True)
        tart("clone", BASE, VM, check=True)
    require_stopped()
    tart("set", VM, "--cpu", "4", "--memory", "8192", "--display", "1920x1080pt", check=True)
    print("共享测试虚拟机已配置。")


@contextlib.contextmanager
def queue():
    HOME.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (HOME / "run.lock").open("a") as lock:
        print("等待共享 macOS 测试机", flush=True)
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def unpack_results(archive, out, allowed):
    # Never extract a link, an absolute path or a traversal from another machine.
    with tarfile.open(archive, "r:") as package:
        for entry in package:
            path = Path(entry.name)
            if not path.parts and entry.isdir():
                continue
            if (not path.parts or path.is_absolute()
                    or (allowed and not allowed.fullmatch(path.parts[0])) or ".." in path.parts
                    or not (entry.isdir() or entry.isfile())):
                raise RuntimeError("无效的虚拟机结果路径：" + entry.name)
            target = out / path
            if entry.isdir():
                target.mkdir(exist_ok=True, parents=True)
            else:
                target.parent.mkdir(exist_ok=True, parents=True)
                with package.extractfile(entry) as source, target.open("xb") as dest:
                    shutil.copyfileobj(source, dest)


@contextlib.contextmanager
def guest(log, *, allow_boot_retry=True, console=None):
    # Only stop the foreground Tart process this invocation started.
    flags = ["--no-graphics", "--no-clipboard", "--no-audio", "--no-usb-accessories"]
    if console:
        flags.append("--vnc-experimental")
    with console.startup(log) if console else contextlib.nullcontext(log) as output:
        with running_guest(log, flags, output, allow_boot_retry, console):
            yield


@contextlib.contextmanager
def running_guest(log, flags, output, allow_boot_retry, console):
    vm = subprocess.Popen([TART, "run", VM, *flags], env=TART_ENV,
                          stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)
    try:
        # A fresh Xcode image may spend several minutes reaching the login session.
        deadline = time.monotonic() + 300
        while vm.poll() is None and time.monotonic() < deadline:
            try:
                probe = tart("exec", VM, "/bin/sh", "-c",
                             'test "$(/usr/bin/stat -f %Su /dev/console)" = "$(/usr/bin/id -un)" '
                             '&& /usr/sbin/sysctl -n hw.model',
                             capture_output=True, text=True, timeout=8)
                if probe.returncode == 0:
                    if not re.fullmatch(r"VirtualMac[0-9]+,[0-9]+", probe.stdout.strip()):
                        raise RuntimeError("目标不是独立 macOS 虚拟机。")
                    break
                vm.wait(timeout=2)
            except subprocess.TimeoutExpired:
                continue
        else:
            # The virtualization service may still be releasing the previous
            # session. Retry only a failed boot, before sending any inputs.
            if (allow_boot_retry and vm.poll() is not None
                    and b"VZErrorDomain Code=1 " in Path(log.name).read_bytes()):
                require_stopped()
                print("虚拟机首次启动失败，确认已停止后重试一次。", flush=True)
                with guest(log, allow_boot_retry=False, console=console):
                    yield
                return
            raise RuntimeError("虚拟机未能启动或客户机代理未就绪，请查看 vm.log。")
        yield
    finally:
        if vm.poll() is None:
            try:
                tart("stop", VM, "--timeout", "20", timeout=35, check=True)
                vm.wait(timeout=10)
            finally:
                if vm.poll() is None:
                    vm.terminate()
                    vm.wait(timeout=10)


def output_folder(parent):
    parent = Path(parent)
    parent.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=parent)).resolve()


def run_job(project, out, snapshot, entry, arguments, allowed=None, *, console=None):
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,62}", project):
        raise ValueError("无效的项目名称。")
    prefix = "/tmp/macos-tests." + project + "."
    print("测试结果", out, flush=True)
    # The worktree may advance while another project holds the lock. Freeze
    # both the file list and its contents before joining the queue.
    with tempfile.TemporaryDirectory(dir=out) as tmp, (out / "vm.log").open("wb") as log:
        archive = Path(tmp) / "source.tar"
        snapshot(archive)
        digest = hashlib.sha256()
        with archive.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        (out / "source.sha256").write_text(digest.hexdigest() + "\n")
        with queue():
            require_stopped()
            with guest(log, console=console):
                work = tart("exec", VM, "/usr/bin/mktemp", "-d", prefix + "XXXXXXXX",
                            capture_output=True, text=True, check=True, timeout=60).stdout.strip()
                if not re.fullmatch(re.escape(prefix) + r"[a-zA-Z0-9]{6,16}", work):
                    raise RuntimeError("虚拟机临时目录无效。")
                try:
                    with archive.open("rb") as stream:
                        tart("exec", "-i", VM, "/usr/bin/tar", "-xf", "-", "-C", work,
                             stdin=stream, timeout=120, check=True)
                    # Pass arguments as argv, never as interpolated shell text.
                    with console.output() if console else contextlib.nullcontext() as stream:
                        return tart("exec", VM, "/usr/bin/env", "MACOS_TEST_PROJECT=" + project,
                                    "MACOS_TEST_RESULTS=" + work + "/results", "/bin/bash", "-c",
                                    'cd "$1" && mkdir results && shift && exec /bin/bash "$@"',
                                    "macos-test-vm", work, entry, *arguments, stdout=stream, timeout=7200).returncode
                finally:
                    try:
                        with archive.open("wb") as stream:
                            tart("exec", VM, "/usr/bin/env", "COPYFILE_DISABLE=1", "/usr/bin/tar",
                                 "-C", work + "/results", "-cf", "-", ".",
                                 stdout=stream, timeout=240, check=True)
                        unpack_results(archive, out if allowed else out / "artifacts", allowed)
                    finally:
                        tart("exec", VM, "/bin/rm", "-rf", work, check=True, timeout=60)


def project_files(inputs):
    """Only explicitly named inputs from the current checkout may leave the host."""
    files = set()
    blocked = (".key", ".p12", ".pfx", ".pem", ".keychain", ".keychain-db", ".mobileprovision")
    for name in inputs:
        root = Path(name)
        if not root.parts or root.is_absolute() or root.parts[0].lower() in ("results", ".build"):
            raise ValueError("无效的输入路径：" + name)
        if ".." in root.parts or root.resolve() != root.absolute() or root.parts[0].startswith("-"):
            raise ValueError("禁止越界路径或符号链接：" + name)
        for path in (root, *sorted(root.rglob("*"))):
            if (path.is_symlink() or any(part.startswith(".") for part in path.parts)
                    or path.name.lower().endswith(blocked) or path.name in ("id_rsa", "id_ed25519")):
                raise ValueError("禁止传输隐藏文件、链接或密钥：" + str(path))
            if path.is_dir():
                continue
            if not path.is_file():
                raise ValueError("无效的项目输入：" + str(path))
            files.add(path)
    return sorted(files)


def main():
    parser = argparse.ArgumentParser(prog="macos-test-vm", description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("setup", help="准备共享测试机和基础镜像")
    commands.add_parser("status", help="查看共享测试机状态，不启动桌面")
    run = commands.add_parser("run", help="排队运行一个项目的 Bash 测试脚本")
    run.add_argument("--project", required=True, help="项目标识，只使用字母、数字、下划线和连字符")
    run.add_argument("--script", required=True, help="相对当前目录的 Bash 脚本，自动随任务传入")
    run.add_argument("--input", action="append", default=[], help="显式传入的文件或目录，可重复")
    run.add_argument("--output", default=".build/macos-tests", help="本机结果根目录")
    run.add_argument("args", nargs=argparse.REMAINDER, help="-- 后为传给脚本的参数")
    args = parser.parse_args()
    if args.action == "status":
        info = json.loads(tart("get", VM, "--format", "json", capture_output=True,
                               timeout=20, check=True).stdout)
        print(VM, info["State"], HOME)
        return 0
    if args.action == "setup":
        with queue():
            setup()
        return 0
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,62}", args.project):
        raise ValueError("无效的项目名称。")
    files = project_files([args.script, *args.input])
    if Path(args.script) not in files:
        raise ValueError("无效的测试脚本。")

    def snapshot(archive):
        with tarfile.open(archive, "w", dereference=True) as package:
            for item in files:
                if not item.is_file() or item.resolve() != item.absolute():
                    raise ValueError("输入已变更：" + str(item))
                package.add(item, recursive=False)

    out = output_folder(Path(args.output) / args.project)
    arguments = args.args[1:] if args.args[:1] == ["--"] else args.args
    return run_job(args.project, out, snapshot, args.script, arguments)


def cli(action):
    # Release the queue even if the caller cancels a job.
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    try:
        sys.exit(action())
    except KeyboardInterrupt:
        sys.exit("隔离运行已中断。")
    except (OSError, ValueError, RuntimeError, tarfile.TarError, subprocess.SubprocessError) as error:
        sys.exit(f"{error} 不会在宿主机运行测试脚本。")


if __name__ == "__main__":
    cli(main)
