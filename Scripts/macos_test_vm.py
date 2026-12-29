#!/usr/bin/python3 -I
"""按项目分配后台 macOS 测试机。同机串行，两台机器可并行。"""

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

HOME = (Path.home() / "Library/Application Support/macOS-TestVM").resolve()
TART = HOME / "tools/tart"
DEFAULT_VM = "macos-test-runner"
FORMULA_VM = "macos-test-runner-2"
# 旧配方工作树通过 runpy 读取 VM 来匹配大文件分块上传。调度只依赖下面的项目路由。
VM = FORMULA_VM
LOCKS = {DEFAULT_VM: "run.lock", FORMULA_VM: "run-2.lock"}


def vm_for_project(project):
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,62}", project):
        raise ValueError("无效的项目名称。")
    name = project.lower().replace("-", "").replace("_", "")
    if name.startswith(("cacrfeedformula", "cacrfeedharmonyos", "feedformula")):
        return FORMULA_VM
    return DEFAULT_VM


BASE = "macos-xcode-27.3-base"
TART_ENV = dict(os.environ, TART_HOME=str(HOME / "tart"), TART_NO_AUTO_PRUNE="1")
RELEASE = "https://github.com/openai/tart/releases/download/2.43.0/tart.tar.gz"
CHECKSUM = "5816bc7d7c292bea1255a0f6a394d3765b07fe776ed899cf8e8de4459a2c1411"
# Golden Gate with Xcode 27.3. Pin the OCI manifest as well as the CLI.
IMAGE = ("ghcr.io/cirruslabs/macos-golden-gate-xcode@sha256:"
         "94b7a957fc748b3e0a8c70a13f51bd81500cd7114b08669525b50446275fc896")


def tart(*args, **kwargs):
    return subprocess.run([TART, *args], env=TART_ENV, **kwargs)


def vm_directory(vm):
    if vm not in LOCKS:
        raise ValueError("未知测试机。")
    # 用户数据目录本身可映射到数据卷。禁止其下的虚拟机或系统盘再重定向到其他位置。
    configured = os.environ.get("MACOS_TEST_VM_HOME")
    if configured and Path(configured).resolve() != HOME:
        raise RuntimeError("MACOS_TEST_VM_HOME 必须指向同一用户数据目录。")
    if HOME not in TART.resolve().parents:
        raise RuntimeError("测试工具必须保存在用户数据目录中。")
    folder = HOME / "tart/vms" / vm
    base = HOME / "tart/vms" / BASE
    for item in (folder, folder / "disk.img", folder / "config.json", folder / "nvram.bin",
                 base, base / "disk.img", base / "config.json", base / "nvram.bin",
                 HOME / LOCKS[vm], HOME / "setup.lock", HOME / (vm + ".initializing")):
        if item.resolve() != item:
            raise RuntimeError("测试机必须保存在用户数据目录中。")
    return folder


def require_stopped(vm):
    vm_directory(vm)
    if not TART.is_file():
        raise RuntimeError("未安装共享测试 Tart 工具。")
    result = tart("get", vm, "--format", "json", capture_output=True, timeout=20)
    if result.returncode:
        raise RuntimeError("共享测试虚拟机不可用：" + result.stderr.decode(errors="replace"))
    info = json.loads(result.stdout)
    if info.get("Running") is not False or str(info.get("State")).lower() != "stopped":
        raise RuntimeError("共享测试虚拟机已在运行或状态不明，拒绝接管其他桌面。")


def setup(vm, *, local_only=False):
    # 调用方持有目标机的运行锁。仅准备工具和镜像时加短锁，不让并行测试相互等待。
    vm_directory(vm)
    with (HOME / "setup.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        _prepare(vm, local_only)


def _prepare(vm, local_only):
    if not TART.exists():
        if local_only:
            raise RuntimeError("缺少本地 Tart，未发起下载。")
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
    marker = HOME / (vm + ".initializing")
    if vm not in machines:
        if BASE not in machines:
            if local_only:
                raise RuntimeError("缺少本地基础镜像，未发起下载。")
            tart("clone", IMAGE, BASE, "--concurrency", "8", check=True)
        marker.touch(mode=0o600)
        tart("clone", BASE, vm, check=True)
        print("已从本地基础镜像克隆", BASE, vm, flush=True)
    require_stopped(vm)
    # 新机只初始化一次。设置中断时保留标记，禁止用重复的机器身份启动。
    identity = ["--random-mac", "--random-serial"] if marker.exists() else []
    tart("set", vm, "--cpu", "4", "--memory", "8192", "--display", "1920x1080pt",
         *identity, check=True)
    marker.unlink(missing_ok=True)
    print("已配置", vm, flush=True)


@contextlib.contextmanager
def queue(vm):
    vm_directory(vm)
    HOME.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (HOME / LOCKS[vm]).open("a") as lock:
        print("等待测试机", vm, flush=True)
        fcntl.flock(lock, fcntl.LOCK_EX)
        print("已取得测试机运行锁", vm, flush=True)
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
def guest(log, *, vm, allow_boot_retry=True, console=None):
    # Only stop the foreground Tart process this invocation started.
    flags = ["--no-graphics", "--no-clipboard", "--no-audio", "--no-usb-accessories"]
    if console:
        flags.append("--vnc-experimental")
    with console.startup(log) if console else contextlib.nullcontext(log) as output:
        with running_guest(log, flags, output, allow_boot_retry, console, vm):
            yield


@contextlib.contextmanager
def running_guest(log, flags, output, allow_boot_retry, console, vm):
    process = subprocess.Popen([TART, "run", vm, *flags], env=TART_ENV,
                               stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)
    try:
        # A fresh Xcode image may spend several minutes reaching the login session.
        deadline = time.monotonic() + 300
        while process.poll() is None and time.monotonic() < deadline:
            try:
                probe = tart("exec", vm, "/bin/sh", "-c",
                             'test "$(/usr/bin/stat -f %Su /dev/console)" = "$(/usr/bin/id -un)" '
                             '&& /usr/sbin/sysctl -n hw.model',
                             capture_output=True, text=True, timeout=8)
                if probe.returncode == 0:
                    if not re.fullmatch(r"VirtualMac[0-9]+,[0-9]+", probe.stdout.strip()):
                        raise RuntimeError("目标不是独立 macOS 虚拟机。")
                    break
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                continue
        else:
            # The virtualization service may still be releasing the previous
            # session. Retry only a failed boot, before sending any inputs.
            if (allow_boot_retry and process.poll() is not None
                    and b"VZErrorDomain Code=1 " in Path(log.name).read_bytes()):
                require_stopped(vm)
                print("虚拟机首次启动失败，确认已停止后重试一次。", flush=True)
                with guest(log, vm=vm, allow_boot_retry=False, console=console):
                    yield
                return
            raise RuntimeError("虚拟机未能启动或客户机代理未就绪，请查看 vm.log。")
        yield
    finally:
        if process.poll() is None:
            try:
                tart("stop", vm, "--timeout", "20", timeout=35, check=True)
                process.wait(timeout=10)
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=10)


def output_folder(parent):
    parent = Path(parent)
    parent.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=parent)).resolve()


def run_job(project, out, snapshot, entry, arguments, allowed=None, *, console=None, transfer=None):
    vm = vm_for_project(project)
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
        with queue(vm):
            if (HOME / (vm + ".initializing")).exists():
                raise RuntimeError(vm + " 初始化未完成，需先执行 setup。")
            require_stopped(vm)
            with guest(log, vm=vm, console=console):
                work = tart("exec", vm, "/usr/bin/mktemp", "-d", prefix + "XXXXXXXX",
                            capture_output=True, text=True, check=True, timeout=60).stdout.strip()
                if not re.fullmatch(re.escape(prefix) + r"[a-zA-Z0-9]{6,16}", work):
                    raise RuntimeError("虚拟机临时目录无效。")
                try:
                    with archive.open("rb") as stream:
                        if transfer:
                            transfer(tart, vm, work, stream)
                        else:
                            tart("exec", "-i", vm, "/usr/bin/tar", "-xf", "-", "-C", work,
                                 stdin=stream, timeout=120, check=True)
                    # Pass arguments as argv, never as interpolated shell text.
                    with console.output() if console else contextlib.nullcontext() as stream:
                        return tart("exec", vm, "/usr/bin/env", "MACOS_TEST_PROJECT=" + project,
                                    "MACOS_TEST_RUNNER=" + vm,
                                    "MACOS_TEST_RESULTS=" + work + "/results", "/bin/bash", "-c",
                                    'cd "$1" && mkdir results && shift && exec /bin/bash "$@"',
                                    "macos-test-vm", work, entry, *arguments, stdout=stream, timeout=7200).returncode
                finally:
                    try:
                        with archive.open("wb") as stream:
                            tart("exec", vm, "/usr/bin/env", "COPYFILE_DISABLE=1", "/usr/bin/tar",
                                 "-C", work + "/results", "-cf", "-", ".",
                                 stdout=stream, timeout=240, check=True)
                        unpack_results(archive, out if allowed else out / "artifacts", allowed)
                    finally:
                        tart("exec", vm, "/bin/rm", "-rf", work, check=True, timeout=60)


def project_files(inputs):
    """Only explicitly named inputs from the current checkout may leave the host."""
    files = set()
    blocked = (".key", ".p8", ".p12", ".pfx", ".pem", ".cer", ".keychain", ".keychain-db",
               ".mobileprovision", ".provisionprofile")
    private_names = {"id_rsa", "id_ed25519", "secrets.json", "credentials.json"}
    for name in inputs:
        root = Path(name)
        if not root.parts or root.is_absolute() or root.parts[0].lower() in ("results", ".build"):
            raise ValueError("无效的输入路径：" + name)
        if ".." in root.parts or root.resolve() != root.absolute() or root.parts[0].startswith("-"):
            raise ValueError("禁止越界路径或符号链接：" + name)
        for path in (root, *sorted(root.rglob("*"))):
            filename = path.name.lower()
            if (path.is_symlink() or any(part.startswith(".") for part in path.parts)
                    or filename.endswith(blocked) or filename in private_names):
                raise ValueError("禁止传输隐藏文件、链接或密钥：" + str(path))
            if path.is_dir():
                continue
            if not path.is_file():
                raise ValueError("无效的项目输入：" + str(path))
            files.add(path)
    return sorted(files)


def main(*, fixed_project=None, transfer=None):
    parser = argparse.ArgumentParser(prog="macos-test-vm", description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    prepare = commands.add_parser("setup", help="从同一基础镜像准备测试机")
    prepare.add_argument("--project", help="仅配置该项目所属的工作机")
    prepare.add_argument("--local-only", action="store_true", help="禁止下载工具和基础镜像")
    status = commands.add_parser("status", help="查看两台测试机状态，不启动桌面")
    status.add_argument("--project", help="仅查询该项目所属的工作机")
    run = commands.add_parser("run", allow_abbrev=False, help="排队运行一个项目的 Bash 测试脚本")
    if fixed_project is None:
        run.add_argument("--project", required=True, help="项目标识，只使用字母、数字、下划线和连字符")
    else:
        run.set_defaults(project=fixed_project)
    run.add_argument("--script", required=True, help="相对当前目录的 Bash 脚本，自动随任务传入")
    run.add_argument("--input", action="append", default=[], help="显式传入的文件或目录，可重复")
    run.add_argument("--output", default=".build/macos-tests", help="本机结果根目录")
    run.add_argument("args", nargs=argparse.REMAINDER, help="-- 后为传给脚本的参数")
    args = parser.parse_args()
    if args.action in ("status", "setup"):
        targets = (vm_for_project(args.project),) if args.project is not None else tuple(LOCKS)
        for vm in targets:
            folder = vm_directory(vm)
            if args.action == "setup":
                with queue(vm):
                    setup(vm, local_only=args.local_only)
            else:
                info = json.loads(tart("get", vm, "--format", "json", capture_output=True,
                                       timeout=20, check=True).stdout)
                print(vm, info["State"], LOCKS[vm], folder)
        return 0
    vm_for_project(args.project)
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
    return run_job(args.project, out, snapshot, args.script, arguments, transfer=transfer)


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
