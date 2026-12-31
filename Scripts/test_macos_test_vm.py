"""无需启动 Tart 的工作机路由、并发与本地克隆回归测试。"""
import fcntl
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import macos_test_vm as driver


class RoutingTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        binary = self.home / "tools/tart"
        binary.parent.mkdir()
        binary.touch()
        patch = mock.patch.multiple(driver, HOME=self.home, TART=binary)
        patch.start()
        self.addCleanup(patch.stop)

    def test_quick_reply_setup_uses_only_its_own_queue(self):
        import ui_vm
        def scheduled(command, **kwargs):
            self.assertFalse((self.home / "run.lock").exists())
            self.assertEqual(command[:3], ["cacr-build", "run", "--"])
            self.assertIn("ui_keyboard.py", command[-2])
            self.assertEqual(command[-1], "--setup")
            self.assertTrue(kwargs["check"])
        with mock.patch.object(ui_vm.ui_keyboard, "setup"), mock.patch.object(driver, "setup") as setup, \
                mock.patch("subprocess.run", side_effect=scheduled) as build, \
                mock.patch("sys.argv", ["ui_vm.py", "--setup"]):
            ui_vm.main()
        build.assert_called_once()
        setup.assert_called_once_with("macos-test-runner")
        self.assertTrue((self.home / "run.lock").exists())
        self.assertFalse((self.home / "run-2.lock").exists())

    def test_sparkle_binary_requires_pinned_manifest_checksum_and_an_independent_copy(self):
        import hashlib
        import ui_packages
        url = "https://github.com/sparkle-project/Sparkle"
        pin = {"identity": "sparkle", "location": url, "state": {"version": "2.10.1", "revision": "b" * 40}}
        ui = self.home / "QuickReplyUI"
        repo = ui / "SourcePackages/repositories/Sparkle-09d89c53"
        repo.mkdir(parents=True)
        source = self.home / "artifacts"
        source.mkdir()
        archive = source / "https___github_com_sparkle_project_Sparkle_releases_download_2_10_1_Sparkle_for_Swift_Package_Manager_zip"
        dest = ui / "artifacts" / archive.name
        content = b"pinned package"
        manifest = 'let checksum = "' + hashlib.sha256(content).hexdigest() + '"\n'
        with mock.patch("subprocess.check_output", return_value=manifest) as git:
            archive.write_bytes(b"tampered")
            ui_packages.seed_sparkle(source, ui, [pin])
            self.assertFalse(dest.exists())
            archive.write_bytes(content)
            ui_packages.seed_sparkle(source, ui, [dict(pin, location="https://example.org/Sparkle")])
            self.assertFalse(dest.exists())
            ui_packages.seed_sparkle(source, ui, [pin])
            self.assertIn("b" * 40 + ":Package.swift", git.call_args.args[0])
            self.assertEqual(dest.read_bytes(), content)
            self.assertFalse(dest.samefile(archive))
            dest.write_bytes(b"existing")
            ui_packages.seed_sparkle(source, ui, [pin])
            self.assertEqual(dest.read_bytes(), b"existing")

    def test_ui_cache_reuses_only_available_pinned_revisions_with_canonical_origins(self):
        import ui_packages
        origin = "https://github.com/Example/Tools"
        pin = {"identity": "tools", "location": origin, "state": {"revision": "b" * 40}}
        source = self.home / "swift-tests/repositories/Tools-a32df349"
        source.mkdir(parents=True)
        target = self.home / "QuickReplyUI/SourcePackages/repositories"
        with mock.patch("subprocess.check_output", return_value=origin + ".git\n"), \
                mock.patch("subprocess.run", return_value=mock.Mock(returncode=1)) as git:
            ui_packages.seed_repositories(source.parent, target, [pin])
        self.assertEqual(len(git.call_args_list), 1)
        self.assertIn("b" * 40 + "^{commit}", git.call_args.args[0])
        with mock.patch("subprocess.check_output", return_value="https://example.org/Tools"), \
                mock.patch("subprocess.run") as git:
            ui_packages.seed_repositories(source.parent, target, [pin])
            git.assert_not_called()
        def local_git(argv, **kwargs):
            if "clone" in argv:
                self.assertIn("--no-hardlinks", argv)
                self.assertEqual(Path(argv[-2]), source)
                Path(argv[-1]).mkdir()
            return mock.Mock(returncode=0)
        with mock.patch("subprocess.check_output", return_value=origin), \
                mock.patch("subprocess.run", side_effect=local_git) as git:
            ui_packages.seed_repositories(source.parent, target, [pin])
            self.assertEqual(git.call_args.args[0][-1], origin)
            self.assertTrue((target / source.name).is_dir())
            git.reset_mock()
            ui_packages.seed_repositories(source.parent, target, [pin])
            git.assert_not_called()

    def test_ui_uses_the_installed_queue_only_for_the_same_project_and_home(self):
        import ui_vm
        runner = self.home / ".local/bin/macos-test-vm"
        runner.parent.mkdir(parents=True)
        with mock.patch.object(Path, "home", return_value=self.home):
            self.assertIs(ui_vm.job_runner(), driver.run_job)
            runner.write_text("from pathlib import Path\nHOME = Path.home()\n"
                              "def vm_for_project(project): return 'macos-test-runner'\n"
                              "def run_job(): return 'shared'\n")
            self.assertEqual(ui_vm.job_runner()(), "shared")
            with self.assertRaisesRegex(RuntimeError, "调度"):
                runner.write_text(runner.read_text().replace("macos-test-runner", "macos-test-runner-2"))
                ui_vm.job_runner()
            runner.write_text("HOME = None\n")
            with self.assertRaisesRegex(RuntimeError, "调度"):
                ui_vm.job_runner()

    def build_fixture(self):
        project = self.home / "project"
        files = {"Sources/Core/new.swift": "original", "UITests/Support/fixture.swift": "support",
                 "UITests/Tests/QuickReplyUITests.swift": "func testBefore() {}",
                 "Package.swift": "manifest", "Package.resolved": "locked", "UITests/project.yml": "targets",
                 "UITests/UITestApp-Info.plist": "plist"}
        for script in ("ui-test-build.sh", "check-ui-dependencies.rb", "check-ui-diagnostics.sh",
                       "ui_packages.py", "ui-test-guest.sh", "ui-results.py", "setup-signing.sh"):
            files["Scripts/" + script] = script
        for name, contents in files.items():
            file = project / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(contents)
        (project / "Sources/.env").write_text("ignored")
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(project)
        return project, files

    def test_worktree_edits_during_build_wait_cannot_change_frozen_tests_or_report(self):
        import ui_vm
        project, files = self.build_fixture()
        out = self.home / "reports"
        package = self.home / "inputs"
        package.mkdir()
        for name in ("build.json", "build-log.json"):
            (self.home / name).write_text("{}")
        captured = []

        def wait_for_build(command, **kwargs):
            self.assertEqual(command[:5], ["cacr-build", "run", "--wait", "10800", "--"])
            for name in files:
                (project / name).write_text("changed")
            (project / "Sources/late.swift").write_text("later")
            frozen = Path(command[5]).resolve().parent.parent
            captured.append(frozen)
            self.assertNotIn(out, frozen.parents)
            for name, contents in files.items():
                self.assertEqual((frozen / name).read_text(), contents, name)
            self.assertFalse((frozen / "Sources/.env").exists())
            self.assertFalse((frozen / "Sources/late.swift").exists())
            manifest = (frozen / "source.sha256").read_text()
            for name, contents in files.items():
                self.assertIn(f"{hashlib.sha256(contents.encode()).hexdigest()}  {name}\n", manifest)
            return str(package)

        def launch(command, **kwargs):
            if command == ["cacr-build", "active"]:
                return mock.Mock(returncode=1)
            self.assertEqual(Path(command[2]).read_text(), "ui-results.py")
            result = Path(command[3])
            self.assertEqual(json.loads((result / "expected.json").read_text()),
                             ["QuickReplyUITests/QuickReplyUITests/testBefore"])
            self.assertEqual((result / "host-source.sha256").read_bytes(),
                             (captured[0] / "source.sha256").read_bytes())
            return mock.Mock(returncode=0)

        submit = mock.Mock(return_value=0)
        with mock.patch.dict(os.environ, QUICKREPLY_UI_RESULTS=str(out)), \
                mock.patch("sys.argv", ["ui_vm.py", "testBefore"]), \
                mock.patch("subprocess.run", side_effect=launch), \
                mock.patch("subprocess.check_output", side_effect=wait_for_build), \
                mock.patch.object(ui_vm, "job_runner", return_value=submit):
            self.assertEqual(ui_vm.main(), 0)
        self.assertEqual(submit.call_args.args[4], ["QuickReplyUITests/QuickReplyUITests/testBefore"])
        self.assertFalse(captured[0].exists())

    def test_freezing_rejects_redirected_or_changing_inputs(self):
        import ui_vm
        project, _ = self.build_fixture()
        link = Path("Sources/redirect.swift")
        link.symlink_to(project / "Package.swift")
        with self.assertRaisesRegex(RuntimeError, "无效"):
            ui_vm.build_inputs()
        link.unlink()
        read = Path.read_bytes

        def concurrent_edit(path):
            if path == ui_vm.TEST_SOURCE:
                Path("Sources/added.swift").write_text("late")
            return read(path)

        with mock.patch.object(Path, "read_bytes", concurrent_edit), self.assertRaisesRegex(RuntimeError, "变化"):
            ui_vm.build_inputs()

    def test_build_queue_timeout_does_not_submit_a_vm_job(self):
        import ui_vm
        with mock.patch.dict(os.environ, QUICKREPLY_UI_RESULTS=str(self.home)), \
                mock.patch("subprocess.run", return_value=mock.Mock(returncode=1)), \
                mock.patch("subprocess.check_output", side_effect=subprocess.CalledProcessError(1, [])) as run, \
                mock.patch.object(driver, "run_job") as submit, self.assertRaises(subprocess.CalledProcessError):
            ui_vm.execute(["testStatusItemTogglesPanelClosed"])
        run.assert_called_once()
        command = run.call_args.args[0]
        self.assertEqual(command[:5], ["cacr-build", "run", "--wait", "10800", "--"])
        self.assertEqual(Path(command[5]).name, "ui-test-build.sh")
        self.assertFalse(Path(command[5]).parent.parent.exists())
        submit.assert_not_called()

    def test_host_checks_cannot_fall_through_to_unscheduled_builds(self):
        scheduler = self.home / "cacr-build"
        scheduler.write_text("""#!/bin/bash
[[ $1 != active ]] || exit 1
printf '%s' "$*" > "$HOME/called"
exit 42
""")
        scheduler.chmod(0o755)
        swift = self.home / "swift"
        swift.write_text("#!/bin/sh\nexit 43\n")
        swift.chmod(0o755)
        result = subprocess.run(["./Scripts/check.sh", "--coverage"],
                                env={"HOME": str(self.home), "PATH": f"{self.home}:/bin:/usr/bin"})
        self.assertEqual(result.returncode, 42)
        self.assertEqual((self.home / "called").read_text(), "run -- ./Scripts/check.sh --coverage")

    def test_host_gate_reuses_the_scheduled_swift_workspace(self):
        scheduler = self.home / "cacr-build"
        scheduler.write_text("#!/bin/sh\n[ \"$1\" = active ]\n")
        scheduler.chmod(0o755)
        swift = self.home / "swift"
        swift.write_text("#!/bin/sh\n[ \"$1\" = format ] && exit 0\n"
                         "printf '%s\\n' \"$@\" > \"$HOME/args\"\nexit 42\n")
        swift.chmod(0o755)
        scratch = self.home / "swift-build"
        result = subprocess.run(["./Scripts/check.sh"], env={
            "HOME": str(self.home), "PATH": f"{self.home}:/bin:/usr/bin",
            "CACR_SWIFT_SCRATCH": str(scratch), "CARGO_TARGET_DIR": str(self.home / "target"),
            "CARGO_BUILD_JOBS": "1", "TMPDIR": str(self.home)})
        self.assertEqual(result.returncode, 42)
        args = (self.home / "args").read_text().splitlines()
        self.assertEqual(args[args.index("--scratch-path") + 1], str(scratch))

    def test_local_app_and_package_use_one_scheduled_build_and_swiftpm_output(self):
        project = self.home / "project"
        products = self.home / "actual products"
        cache = self.home / "package cache"
        scratch = self.home / "swift scratch"
        for path in (project / "Scripts", project / "Resources", products / "Sparkle.framework",
                     products / "Localization.bundle", products / "ExampleTests.bundle"):
            path.mkdir(parents=True)
        for name in ("build.sh", "Scripts/package.sh", "Resources/Info.plist", "Scripts/swift-workspace.sh"):
            if Path(name).is_file():
                shutil.copyfile(name, project / name)
                (project / name).chmod(0o700)
        (project / "Resources/AppIcon.icns").touch()
        (products / "QuickReply").write_text("binary")

        def executable(path, body):
            path.write_text("#!/bin/bash\nset -eu\n" + body)
            path.chmod(0o700)

        executable(project / "Scripts/setup-signing.sh", '[[ "$1" == --check-only ]]; echo test')
        executable(project / "Scripts/release-binary.sh", 'cp "$1" "$2"')
        executable(self.home / "xcrun", "exit 1")
        # Stop at the signing boundary, before touching any keychain or creating a disk image.
        executable(self.home / "codesign", "exit 43")
        executable(self.home / "swift", """
[[ $1 == build ]]
if [[ " $* " == *" --show-bin-path "* ]]; then echo "$HOME/actual products"; exit 0; fi
printf '%s\\n' "$@" > "$HOME/build-arguments"
printenv QUICKREPLY_DISTRIBUTION > "$HOME/distribution" || true
""")
        scheduler = self.home / "cacr-build"
        for entry, mode in (("./build.sh", "debug"), ("./Scripts/package.sh", "release"), ("./build.sh", "ci")):
            with self.subTest(mode=mode):
                if mode == "ci":
                    scheduler.unlink()
                else:
                    executable(scheduler, """
if [[ $1 == active ]]; then [[ -n "$ACTIVE" ]]; exit; fi
[[ "$1 $2" == "run --" && -z "$ACTIVE" ]] || exit 45
shift 2
echo "$*" >> "$HOME/queued"
export ACTIVE=yes CACR_SWIFT_SCRATCH="$HOME/swift scratch" CACR_SWIFT_PACKAGE_CACHE="$HOME/package cache"
export CARGO_BUILD_JOBS=3 TMPDIR="$HOME"
exec "$@"
""")
                arguments = [entry, "debug"] if mode == "debug" else [entry]
                result = subprocess.run(arguments, cwd=project, text=True, capture_output=True, env={
                    "HOME": str(self.home), "ACTIVE": "", "PATH": f"{self.home}:/usr/bin:/bin"})
                queued = self.home / "queued"
                if mode != "ci":
                    self.assertTrue(queued.is_file(), "构建入口未排队")
                    self.assertEqual(queued.read_text().splitlines(), [" ".join(arguments)])
                    queued.unlink()
                self.assertEqual(result.returncode, 43, result.stderr)
                args = (self.home / "build-arguments").read_text().splitlines()
                self.assertEqual(args[args.index("-c") + 1], "debug" if mode == "debug" else "release")
                self.assertEqual((self.home / "distribution").read_text().strip(), "" if mode == "debug" else "1")
                if mode == "ci":
                    self.assertNotIn("--scratch-path", args)
                else:
                    for flag, value in (("--scratch-path", str(scratch)), ("--cache-path", str(cache)), ("--jobs", "3")):
                        self.assertEqual(args[args.index(flag) + 1], value)
                app = project / "build/CaCrQuickReply.app/Contents"
                self.assertEqual((app / "MacOS/CaCrQuickReply").read_text(), "binary")
                self.assertTrue((app / "Resources/Localization.bundle").is_dir())
                self.assertFalse((app / "Resources/ExampleTests.bundle").exists())
                self.assertTrue((app / "Frameworks/Sparkle.framework").is_dir())
        executable(scheduler, '[[ $1 == active ]] && exit 1\nexit 42')
        (self.home / "build-arguments").unlink()
        for entry in ("./build.sh", "./Scripts/package.sh"):
            result = subprocess.run([entry], cwd=project, env={"HOME": str(self.home),
                                    "PATH": f"{self.home}:/usr/bin:/bin"})
            self.assertEqual(result.returncode, 42)
            self.assertFalse((self.home / "build-arguments").exists())

    def test_guest_is_run_only_and_host_package_is_verified_before_queue(self):
        import ui_vm
        script = Path(ui_vm.__file__).with_name("ui-test-guest.sh").read_text()
        self.assertNotIn("xcodebuild build-for-testing", script)
        self.assertNotIn("xcodegen generate", script)
        self.assertIn("test-without-building", script)
        self.assertIn("-xctestrun", script)
        package = self.home / "package"
        package.mkdir()
        (package / "tests.tgz").write_bytes(b"changed")
        (package / "tests.sha256").write_text("0" * 64 + "  tests.tgz\n")
        with mock.patch.object(driver, "queue") as queue:
            with self.assertRaisesRegex(RuntimeError, "校验"):
                ui_vm.snapshot(self.home / "input.tar", package)
            queue.assert_not_called()

    def test_legacy_home_cannot_redirect_the_scheduler(self):
        other = self.home / "other"
        expected = self.home / "Library/Application Support/macOS-TestVM"
        env = dict(os.environ, HOME=str(self.home), MACOS_TEST_VM_HOME=str(other))
        result = subprocess.run(["/usr/bin/python3", "-IB", driver.__file__, "setup",
                                 "--project", "cacrfeedformula", "--local-only"],
                                env=env, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(other.exists())
        self.assertIn("用户数据目录", result.stderr)
        self.assertFalse(expected.exists())

    def test_worker_locks_and_disk_cannot_be_redirected(self):
        vm = "macos-test-runner-2"
        for relative in ("run-2.lock", "setup.lock", "tart/vms/" + vm + "/disk.img"):
            with self.subTest(relative=relative):
                item = self.home / relative
                item.parent.mkdir(parents=True, exist_ok=True)
                item.symlink_to(self.home / "redirected")
                try:
                    with self.assertRaisesRegex(RuntimeError, "用户数据目录"):
                        with driver.queue(vm):
                            pass
                    self.assertFalse((self.home / "redirected").exists())
                finally:
                    item.unlink()

    def test_runner_disk_cannot_escape_the_user_data_directory(self):
        target = self.home / "tart/vms/macos-test-runner-2"
        target.parent.mkdir(parents=True)
        other = self.home / "outside"
        other.mkdir()
        target.symlink_to(other)
        with mock.patch.object(driver, "tart") as cli:
            with self.assertRaisesRegex(RuntimeError, "数据目录"):
                driver.setup("macos-test-runner-2", local_only=True)
            cli.assert_not_called()

    def test_each_project_uses_the_expected_runner(self):
        for name in ("cacrfeedformula", "CaCrFeedFormula-HarmonyOS", "cacrfeedformula_harmonyos",
                     "cacrfeedformula-web", "cacrfeedformula-site", "cacrfeedformula-a2ae"):
            self.assertEqual(driver.vm_for_project(name), "macos-test-runner-2", name)
        for name in ("cacrquickreply", "cacrframeisle", "sample"):
            self.assertEqual(driver.vm_for_project(name), "macos-test-runner", name)
        for name in ("../cacrfeedformula", "-x", "", "a" * 64):
            with self.assertRaises(ValueError):
                driver.vm_for_project(name)

    def test_distinct_locks_allow_both_groups_but_never_a_second_job_in_one_group(self):
        first = driver.vm_for_project("cacrquickreply")
        second = driver.vm_for_project("cacrfeedformula")
        with driver.queue(first):
            with (self.home / "run.lock").open("a") as old:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(old, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with (self.home / "run-2.lock").open("a") as free:
                fcntl.flock(free, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with driver.queue(second):
                with (self.home / "run-2.lock").open("a") as duplicate:
                    with self.assertRaises(BlockingIOError):
                        fcntl.flock(duplicate, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_provision_only_clones_a_local_base_and_keeps_the_new_identity(self):
        vm = "macos-test-runner-2"
        inventory = {"macos-test-runner", driver.BASE}
        calls = []

        def fake(*args, **kwargs):
            calls.append(args)
            if args[0] == "list":
                return subprocess.CompletedProcess(args, 0, "\n".join(inventory))
            if args[0] == "clone":
                self.assertEqual(args[1:], (driver.BASE, vm))
                inventory.add(vm)
            else:
                self.assertEqual(args[1], vm)
            return subprocess.CompletedProcess(args, 0, b'{"State":"stopped","Running":false}')

        with mock.patch.object(driver, "tart", side_effect=fake):
            driver.setup(vm, local_only=True)
            driver.setup(vm, local_only=True)
        self.assertEqual(sum(cmd[0] == "clone" for cmd in calls), 1)
        self.assertEqual(sum("--random-serial" in cmd for cmd in calls), 1)
        self.assertEqual(sum("--random-mac" in cmd for cmd in calls), 1)
        self.assertFalse(any(driver.IMAGE in cmd for cmd in calls))

    def test_missing_local_base_never_falls_back_to_download_or_another_machine(self):
        with mock.patch.object(driver, "tart", return_value=subprocess.CompletedProcess([], 0, "macos-test-runner\n")) as call:
            with self.assertRaises(RuntimeError):
                driver.setup("macos-test-runner-2", local_only=True)
            self.assertEqual(call.call_count, 1)

    def test_vm_choice_applies_to_every_step_including_failure_cleanup(self):
        out = self.home / "out"
        out.mkdir()
        target = "macos-test-runner-2"
        project = "cacrfeedformula-harmonyos"
        calls = []

        def fake(*args, **kwargs):
            calls.append(args)
            self.assertEqual(args[0], "exec")
            self.assertEqual(args[2 if args[1] == "-i" else 1], target)
            data = "/tmp/macos-tests." + project + ".Abc1234\n" if "/usr/bin/mktemp" in args else ""
            if "-cf" in args:
                with driver.tarfile.open(fileobj=kwargs["stdout"], mode="w"):
                    pass
            return subprocess.CompletedProcess(args, 23 if "/bin/bash" in args else 0, data)

        with mock.patch.object(driver, "tart", side_effect=fake), \
                mock.patch.object(driver, "guest") as guest, mock.patch.object(driver, "require_stopped") as stopped:
            status = driver.run_job(project, out, lambda path: path.write_bytes(b"frozen"), "test.sh", [])
        self.assertEqual(status, 23)
        self.assertEqual(guest.call_args.kwargs["vm"], target)
        stopped.assert_called_once_with(target)
        self.assertIn("MACOS_TEST_RUNNER=" + target, next(cmd for cmd in calls if "/bin/bash" in cmd))
        self.assertIn("/bin/rm", calls[-1])
        self.assertTrue((out / "source.sha256").exists())


if __name__ == "__main__":
    unittest.main()
