"""Two fixed shortcuts on the keyboard of this job's private Tart console."""

import contextlib
import errno
import os
import re
import shutil
import subprocess
import sys
import threading
from pathlib import Path

VERSION = "2.0.0"
# Each activity is consumed once, only within the test that requested it.
CASES = {
    "testCustomGlobalHotkeyOpensPanel": ("peek",),
    "testManagerPhraseShortcutRecorderReportsConflict": ("peek",),
    "testShortcutRecorderCapturesACurrentlyRegisteredShortcut": ("peek",),
    "testScreenshotHotkeyOverlayCancelsFromQuickBarAndRightClick": ("capture", "capture"),
}
# On the Tart 2.43 macOS console, Alt is Command and Meta is Option. Super is ignored.
CHORDS = {"peek": "ctrl-alt-meta-k", "capture": "ctrl-alt-meta-x"}


def interpreter(home):
    return home / "tools" / ("vncdotool-" + VERSION) / "bin/python"


def setup(home):
    python = interpreter(home)
    if not shutil.which("uv"):
        raise RuntimeError("缺少部署虚拟键盘所需的 uv。")
    if not python.exists():
        subprocess.run(["uv", "venv", "--python", "3.12", python.parent.parent], check=True)
    subprocess.run(["uv", "pip", "install", "--python", python, "vncdotool==" + VERSION], check=True)


def for_tests(names, home):
    selected = {name.split("/")[-1] for name in names}.intersection(CASES)
    if not selected:
        return None
    python = interpreter(home)
    if not python.is_file():
        raise RuntimeError("虚拟键盘未安装。由代理运行 Scripts/ui-test.sh --setup 修复。")
    if Path(sys.prefix).resolve() != python.parent.parent.resolve():
        os.execv(python, [str(python), "-IB", *sys.argv])
    return Keyboard(selected)


@contextlib.contextmanager
def lines(handler, terminal=False):
    # Tart uses line buffering on terminals. Keep its one-time URL out of files and argv.
    read, write = os.openpty() if terminal else os.pipe()
    errors = []

    def consume():
        with os.fdopen(read, "rb") as stream:
            try:
                for line in stream:
                    # Forward every test line even after an invalid request. Never echo Tart's raw terminal.
                    if not terminal:
                        sys.stdout.buffer.write(line)
                        sys.stdout.buffer.flush()
                    if not errors:
                        try:
                            handler(line)
                        except Exception as exc:
                            errors.append(type(exc).__name__)
            except OSError as exc:
                if not terminal or exc.errno != errno.EIO:
                    errors.append(type(exc).__name__)

    thread = threading.Thread(target=consume, daemon=True)
    thread.start()
    try:
        yield write
    finally:
        os.close(write)
        thread.join(timeout=10)
    if errors or thread.is_alive():
        kind = errors[0] if errors else "Timeout"
        raise RuntimeError(f"虚拟键盘通道异常（{kind}），测试结果无效。") from None


class Keyboard:
    def __init__(self, selected):
        self.pending = {case: list(CASES[case]) for case in selected}
        self.active = None
        self.endpoint = None
        self.client = None

    @contextlib.contextmanager
    def startup(self, log):
        self.endpoint = None

        def receive(raw):
            if b"vnc://" not in raw.lower():
                log.write(raw)
                log.flush()
                return
            match = re.fullmatch(rb"VNC server is running at vnc://:([^@\s]+)@127\.0\.0\.1:(\d+)", raw.strip())
            if not match or self.endpoint or not 0 < int(match[2]) <= 65535:
                self.endpoint = None
                raise RuntimeError("虚拟机控制台地址异常。")
            self.endpoint = (int(match[2]), match[1].decode())

        try:
            with lines(receive, terminal=True) as fd:
                yield fd
        finally:
            self.endpoint = None

    @contextlib.contextmanager
    def output(self):
        from vncdotool import api

        if not self.endpoint:
            raise RuntimeError("本次虚拟机没有提供本地键盘通道。")
        port, password = self.endpoint
        try:
            self.client = api.connect(f"127.0.0.1::{port}", password=password, timeout=5)
            with lines(self.observe) as fd:
                yield fd
            if any(self.pending.values()):
                raise RuntimeError("未执行全部虚拟键盘操作。")
        finally:
            try:
                if self.client:
                    self.client.disconnect()
            finally:
                self.client = None
                api.shutdown()

    def observe(self, raw):
        line = raw.decode(errors="replace").strip()
        case = re.fullmatch(r"Test Case '-\[QuickReplyUITests.QuickReplyUITests (test\w+)\]' (\w+).*", line)
        if case:
            self.active = case[1] if case[2] == "started" else None
        request = re.fullmatch(r"t =\s*[0-9.]+s\s+QuickReply virtual keyboard (peek|capture)", line)
        if not request:
            return
        pending = self.pending.get(self.active)
        if not pending or request[1] != pending[0]:
            raise RuntimeError("虚拟键盘请求与当前用例不符。")
        self.client.keyPress(CHORDS[pending[0]])
        pending.pop(0)
        print("已向本次虚拟机发送快捷键", self.active, request[1], flush=True)


if __name__ == "__main__":
    if sys.argv[1:] != ["--setup"]:
        sys.exit("只接受 --setup 参数。")
    subprocess.run(["cacr-build", "active"], check=True)
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from macos_test_vm import HOME
    setup(HOME)
