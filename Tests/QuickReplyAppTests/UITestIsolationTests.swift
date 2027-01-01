import Foundation
import Testing

@testable import QuickReply

struct UITestIsolationTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func vmDirectory(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/macOS-TestVM")
    }

    private func run(_ script: String, _ arguments: [String] = [], home: URL) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = root.appendingPathComponent("Scripts/" + script)
        process.arguments = arguments
        process.environment = [
            "LANG": "en_US.UTF-8", "PATH": "\(home.path):/usr/bin:/bin", "HOME": home.path,
            "QUICKREPLY_UI_RESULTS": home.appendingPathComponent("output").path,
            "QUICKREPLY_UI_GUEST": "1",
            "CI": "true",
        ]
        if script == "setup-signing.sh" {
            // Even a missing guard must never let this fixture invoke security or openssl.
            process.environment?["PATH"] = home.path
        }
        if script == "macos_test_vm.py" { process.currentDirectoryURL = home }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let log = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: log, as: UTF8.self))
    }

    @Test(arguments: ["local", "actions", "wrongArchitecture"])
    func packagesIdentifyTheBuiltAppAndExportExactPaths(_ scenario: String) throws {
        let home = try TestSupport.makeTempDirectory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: home) }
        for directory in ["Scripts", "Resources"] {
            try fm.createDirectory(at: home.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        for file in ["Scripts/package.sh", "Scripts/swift-workspace.sh", "Resources/Info.plist"] {
            try fm.copyItem(at: root.appendingPathComponent(file), to: home.appendingPathComponent(file))
        }
        func stub(_ name: String, _ script: String) throws {
            let file = home.appendingPathComponent(name)
            try ("#!/bin/bash\nset -eu\n" + script).write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        try stub(
            "build.sh",
            """
            [[ "$1" == release ]]
            dir=build/CaCrQuickReply.app/Contents
            mkdir -p "$dir/MacOS"
            cp Resources/Info.plist "$dir/Info.plist"
            plutil -replace CFBundleShortVersionString -string 1.2.3 "$dir/Info.plist"
            echo app > "$dir/MacOS/CaCrQuickReply"
            """)
        try stub(
            "xcrun",
            """
            [[ "$*" == 'lipo -archs build/CaCrQuickReply.app/Contents/MacOS/CaCrQuickReply' ]]
            echo "$ARCHS"
            """)
        try stub("diskutil", #"echo image > "${!#}""#)
        try stub("hdiutil", "exit 1")
        let output = home.appendingPathComponent("actions-output")
        let process = Process()
        process.executableURL = home.appendingPathComponent("Scripts/package.sh")
        process.environment = [
            "PATH": "\(home.path):/usr/bin:/bin", "HOME": home.path, "TMPDIR": home.path,
            "ARCHS": scenario == "wrongArchitecture" ? "x86_64 arm64" : "arm64",
        ]
        if scenario != "local" { process.environment?["GITHUB_OUTPUT"] = output.path }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let dist = home.appendingPathComponent("dist")
        if scenario == "wrongArchitecture" {
            #expect(process.terminationStatus != 0)
            #expect(!fm.fileExists(atPath: output.path))
            #expect((try? fm.contentsOfDirectory(atPath: dist.path))?.isEmpty != false)
            return
        }
        try #require(process.terminationStatus == 0)
        let name = "CaCrQuickReply-1.2.3-macOS-arm64"
        #expect(try fm.contentsOfDirectory(atPath: dist.path).sorted() == [name + ".dmg", name + ".zip"])
        if scenario == "actions" {
            #expect(try String(contentsOf: output, encoding: .utf8) == "dmg=dist/\(name).dmg\nzip=dist/\(name).zip\n")
        }
    }

    @Test(arguments: [
        "release", "missingDSYM", "differentUUID", "plain", "stripFailure", "unstripped",
        "supportOverride", "testAccess", "testPanel", "testRuntime", "buildPath", "toolchain", "failedRemoval",
    ])
    func releaseKeepsMatchingSymbolsOutsideTheBundle(_ scenario: String) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let source = home.appendingPathComponent("QuickReply")
        let destination = home.appendingPathComponent("CaCrQuickReply")
        let symbols = home.appendingPathComponent("Symbols")
        let debugInfo = "QuickReply.dSYM/Contents/Resources/DWARF/QuickReply"
        try Data(scenario.utf8).write(to: source)
        if scenario != "missingDSYM" {
            let file = home.appendingPathComponent(debugInfo)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("symbols".utf8).write(to: file)
        }
        let tool = home.appendingPathComponent("xcrun")
        let commands = #"""
            #!/bin/bash
            set -eu
            mode=$(cat "$HOME/QuickReply")
            case "$1" in
              lipo) echo arm64 ;;
              dwarfdump)
                id=00000000-1111-2222-3333-444444444444
                if [[ $mode == differentUUID && $* == *dSYM* ]]; then id=00000000-1111-2222-3333-555555555555; fi
                echo "UUID: $id (arm64) $3" ;;
              nm)
                if [[ $mode == plain ]]; then echo '_$s14QuickReplyCore'
                elif [[ $3 == */CaCrQuickReply && $mode != unstripped ]]; then echo __mh_execute_header
                else printf '%s\n' '_$s3K7t' '_$s3X4n'; fi ;;
              otool)
                if [[ $mode == toolchain || $mode == failedRemoval ]]; then
                  printf 'cmd LC_RPATH\ncmdsize 120\npath /Applications/Xcode Beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-6.2/macosx (offset 12)\n'
                fi
                printf 'cmd LC_RPATH\ncmdsize 48\npath @executable_path/../Frameworks (offset 12)\n' ;;
              install_name_tool)
                [[ $mode != failedRemoval && $2 == -delete_rpath && $3 == "/Applications/Xcode Beta.app/"* ]] || exit 9
                printf stripped > "$4" ;;
              strip)
                [[ $mode != stripFailure ]] || exit 9
                case "$mode" in
                  supportOverride) printf 'binary\0QUICKREPLY_SUPPORT_DIR\0' ;;
                  testAccess) printf 'binary\0QUICKREPLY_UITEST_SCREEN_RECORDING\0' ;;
                  testPanel) printf 'binary\0UITestPasteTarget\0' ;;
                  testRuntime) printf 'binary\0XCTestBundlePath\0' ;;
                  buildPath) printf 'binary\0/Volumes/data/CaCrBuild/trees/fixture/checkouts/lib/Source.swift\0' ;;
                  toolchain|failedRemoval) printf 'binary\0/Applications/Xcode Beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-6.2/macosx\0' ;;
                  *) printf stripped ;;
                esac > "$3" ;;
              *) exit 2 ;;
            esac
            """#
        try commands.write(to: tool, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let (status, output) = try run(
            "release-binary.sh", [source.path, destination.path, symbols.path], home: home)
        let accepted = scenario == "release" || scenario == "toolchain"
        #expect((status == 0) == accepted, Comment(rawValue: output))
        #expect(try Data(contentsOf: source) == Data(scenario.utf8))
        if accepted {
            let saved = symbols.appendingPathComponent("00000000-1111-2222-3333-444444444444/" + debugInfo)
            #expect(try Data(contentsOf: saved) == Data("symbols".utf8))
            #expect(try Data(contentsOf: destination) == Data("stripped".utf8))
        }
    }

    @Test(arguments: [
        "asan", "tsan", "coverage", "missingProducts", "missingRuntime", "runtimeReport", "badMode", "noResults",
        "repeatTarget",
        "missingTarget", "repeatCase", "wrongCase", "extraSummary", "skipped", "invalidXML",
    ])
    func sanitizerGatesRequireSeparateInstrumentationAndCleanRuns(_ scenario: String) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let mode = ["tsan", "coverage"].contains(scenario) ? scenario : (scenario == "badMode" ? "asan,tsan" : "asan")
        let scripts = home.appendingPathComponent("Scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        for script in ["check.sh", "diagnostics.sh", "swift-results.py", "swift-workspace.sh"] {
            let file = root.appendingPathComponent("Scripts/\(script)")
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.copyItem(at: file, to: scripts.appendingPathComponent(script))
            }
        }
        let swift = #"""
            #!/bin/bash
            set -eu
            echo "$*" >> "$HOME/arguments"
            products="$HOME/actual products"
            mkdir -p .build
            if [[ $1 == build && " $* " == *" --show-bin-path "* ]]; then
                [[ $SCENARIO != missingProducts ]] || exit 8
                echo "$products"
                exit 0
            fi
            if [[ $1 == package ]]; then
                echo '{"targets":[{"name":"QuickReplyCoreTests","type":"test"},{"name":"QuickReplyAppTests","type":"test"},{"name":"QuickReplyMenuTests","type":"test"}]}'
                exit 0
            fi
            [[ $1 == test ]] || exit 0
            xml=/dev/null
            while (( $# )); do
                if [[ $1 == --xunit-output ]]; then xml=$2; fi
                if [[ $1 == list ]]; then
                    [[ ${LLVM_PROFILE_FILE:-} == .build/swift-results.*/discovery-%p.profraw ]] || exit 7
                    break
                fi
                shift
            done
            echo '<testsuites>' > "$xml"
            summary="✔ Test run with 2 tests in 1 suite passed after 0.001 seconds."
            for target in QuickReplyCoreTests QuickReplyAppTests QuickReplyMenuTests; do
                if [[ $target == QuickReplyAppTests && $SCENARIO == missingTarget ]]; then continue; fi
                if [[ $# -gt 0 ]]; then
                    echo "$target.Example/check(_:)"
                    echo "$target.example()"
                    continue
                fi
                dir="$products/$target.xctest/Contents/MacOS"
                mkdir -p "$dir"
                touch "$dir/$target"
                chmod +x "$dir/$target"
                if [[ $MODE == coverage ]]; then
                    mkdir -p "$products/codecov"
                    touch "$products/codecov/default.profdata"
                fi
                echo "◇ Test run started."
                echo "$summary"
                if [[ $SCENARIO == noResults ]]; then continue; fi
                if [[ $target == QuickReplyAppTests && $SCENARIO == repeatTarget ]]; then target=QuickReplyCoreTests; fi
                second="$target" name="example()" skipped=0
                if [[ $SCENARIO == repeatCase ]]; then second="$target.Example"; name="check(_:)"; fi
                if [[ $SCENARIO == wrongCase ]]; then name="another()"; fi
                if [[ $SCENARIO == skipped ]]; then skipped=1; fi
                cat >> "$xml" <<XML
            <testsuite tests="2" errors="0" failures="0" skipped="$skipped">
                <testcase classname="$target.Example" name="check(_:)"/>
                <testcase classname="$second" name="$name"/>
            </testsuite>
            XML
            done
            if [[ $SCENARIO != invalidXML ]]; then echo '</testsuites>' >> "$xml"; fi
            if [[ $SCENARIO == extraSummary && $# == 0 ]]; then echo "$summary"; fi
            if [[ $SCENARIO == runtimeReport && $# == 0 ]]; then echo "ERROR: AddressSanitizer: fixture"; fi
            """#
        let inspect = #"""
            #!/bin/bash
            set -eu
            [[ -x "$2" && "$2" == "$HOME/actual products/"* ]] || exit 9
            if [[ $SCENARIO == missingRuntime && $* == *QuickReplyAppTests* ]]; then exit 0; fi
            echo "@rpath/libclang_rt.${MODE}_osx_dynamic.dylib"
            """#
        let coverage = #"""
            #!/bin/bash
            set -eu
            [[ "$1 $2" == 'llvm-cov report' && -x "$3" && "$3" == "$HOME/actual products/"* ]]
            [[ "$*" == *"-instr-profile=$HOME/actual products/codecov/default.profdata"* ]]
            [[ "$*" == *"-object $HOME/actual products/QuickReplyCoreTests.xctest"* ]]
            [[ "$*" == *"-object $HOME/actual products/QuickReplyMenuTests.xctest"* ]]
            echo 'TOTAL 0 0 0 0 0 0 0 0 90%'
            """#
        for (name, body) in ["swift": swift, "otool": inspect, "xcrun": coverage] {
            let file = home.appendingPathComponent(name)
            try body.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let process = Process()
        process.currentDirectoryURL = home
        process.executableURL = scripts.appendingPathComponent("check.sh")
        process.arguments = mode == "coverage" ? ["--coverage"] : ["--diagnostic", mode]
        process.environment = [
            "PATH": "\(home.path):/usr/bin:/bin", "HOME": home.path, "MODE": mode, "SCENARIO": scenario,
            "LANG": "en_US.UTF-8",
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let succeeds = ["asan", "tsan", "coverage"].contains(scenario)
        #expect((process.terminationStatus == 0) == succeeds, Comment(rawValue: log))
        let arguments = home.appendingPathComponent("arguments")
        if scenario == "badMode" {
            #expect(!FileManager.default.fileExists(atPath: arguments.path))
            return
        }
        let calls = try String(contentsOf: arguments, encoding: .utf8)
        let test = try #require(calls.split(separator: "\n").first { $0.hasPrefix("test ") })
        #expect(test.contains("--sanitize address") == (mode == "asan"))
        #expect(test.contains("--sanitize thread") == (mode == "tsan"))
        #expect(test.contains("--enable-code-coverage") == (mode == "coverage"))
        if succeeds || scenario == "missingProducts" {
            let query = try #require(calls.split(separator: "\n").first { $0.contains("--show-bin-path") })
            #expect(query.contains("--sanitize address") == (mode == "asan"))
            #expect(query.contains("--sanitize thread") == (mode == "tsan"))
            #expect(query.contains("--enable-code-coverage") == (mode == "coverage"))
            #expect(query.contains("--disable-automatic-resolution") == (mode != "coverage"))
        }
        if ["asan", "tsan"].contains(scenario) {
            let discovery = try #require(calls.split(separator: "\n").first { $0.contains(" list ") })
            #expect(discovery.contains("--skip-build"))
            #expect(discovery.contains("--sanitize " + (mode == "asan" ? "address" : "thread")))
        }
    }

    @Test(arguments: ["enabled", "mainMissing", "performanceOff"])
    func frozenUITestsRequireThreadDiagnostics(_ scenario: String) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let options: [String: Any] = [
            "TestingEnvironmentVariables": [
                "DYLD_INSERT_LIBRARIES": scenario == "mainMissing"
                    ? "" : "__DEVELOPERUSRLIB__/libMainThreadChecker.dylib"
            ],
            "UITargetAppPerformanceAntipatternCheckerEnabled": scenario != "performanceOff",
        ]
        let manifest = home.appendingPathComponent("tests.xctestrun")
        try PropertyListSerialization.data(
            fromPropertyList: ["QuickReplyUITests": options], format: .binary, options: 0
        ).write(to: manifest)
        let (status, output) = try run("check-ui-diagnostics.sh", [manifest.path], home: home)
        #expect((status == 0) == (scenario == "enabled"), Comment(rawValue: output))
    }

    @Test func unavailableVMStopsBeforeStartingLocalTools() throws {
        let home = try TestSupport.makeTempDirectory()
        let (status, output) = try run("ui-test.sh", ["testStatusItemTogglesPanelClosed"], home: home)
        #expect(status != 0)
        #expect(output.contains("不会在宿主机运行"), Comment(rawValue: output))
    }

    @Test func unavailableVirtualKeyboardCannotPassOrRunOnHost() throws {
        let home = try TestSupport.makeTempDirectory()
        let (status, output) = try run("ui-test.sh", ["testCustomGlobalHotkeyOpensPanel"], home: home)
        #expect(status != 0)
        #expect(output.contains("虚拟键盘未安装"), Comment(rawValue: output))
        #expect(!FileManager.default.fileExists(atPath: vmDirectory(home).appendingPathComponent("run.lock").path))
    }

    @Test func virtualKeyboardRejectsUnexpectedRequestsAndKeepsCredentialsOutOfLogs() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        // This fixture owns no socket or GUI. It only records which keys the adapter would send.
        let probe = #"""
            import io, os, sys
            from unittest.mock import Mock
            sys.path.insert(0, sys.argv[1])
            from ui_keyboard import Keyboard, CASES
            keyboard = Keyboard(CASES)
            keyboard.client = Mock()
            for case, actions in CASES.items():
                def marker(name):
                    return f"    t =     1.20s QuickReply virtual keyboard {name}\n".encode()
                def reject(action):
                    try:
                        keyboard.observe(marker(action))
                    except RuntimeError:
                        return
                    raise AssertionError("unexpected request accepted")
                reject(actions[0])
                keyboard.observe(f"Test Case '-[QuickReplyUITests.QuickReplyUITests {case}]' started.\n".encode())
                reject("capture" if actions[0] == "peek" else "peek")
                for action in actions:
                    keyboard.observe(marker(action))
                reject(actions[-1])
                keyboard.observe(f"Test Case '-[QuickReplyUITests.QuickReplyUITests {case}]' passed (2.1 seconds).\n".encode())
            for call in keyboard.client.keyPress.call_args_list:
                print("SENT", call.args[0])
            log = io.BytesIO()
            for host in ("127.0.0.1", "192.0.2.1"):
                try:
                    with keyboard.startup(log) as fd:
                        os.write(fd, f"VNC server is running at vnc://:test-only-secret@{host}:53421\n".encode())
                except RuntimeError:
                    if host == "127.0.0.1":
                        raise
                else:
                    if host != "127.0.0.1":
                        raise AssertionError("external endpoint accepted")
            print(log.getvalue())
            """#
        process.arguments = ["-IB", "-c", probe, root.appendingPathComponent("Scripts").path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, Comment(rawValue: log))
        #expect(!log.contains("test-only-secret"))
        let sent = log.split(separator: "\n").filter { $0.hasPrefix("SENT ") }
        #expect(sent.count == 5)
        #expect(sent.filter { $0 == "SENT ctrl-alt-meta-k" }.count == 3)
        #expect(sent.filter { $0 == "SENT ctrl-alt-meta-x" }.count == 2)
    }

    @Test func guestRejectsDirectHostInvocation() throws {
        let home = try TestSupport.makeTempDirectory()
        let (status, output) = try run("ui-test-guest.sh", home: home)
        #expect(status != 0)
        #expect(output.contains("拒绝"))
    }

    @Test func guestSigningRejectsAnOrdinaryWorkspaceBeforeAccessingAnyKeychain() throws {
        let home = try TestSupport.makeTempDirectory()
        let (status, log) = try run("setup-signing.sh", ["--ui-keychain"], home: home)
        #expect(status == 2, Comment(rawValue: log))
        #expect(log.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }

    @Test(arguments: ["success", "sign", "verify"])
    func guestTestsSigningOnACopyBeforeTouchingEitherBundle(_ failure: String) throws {
        let home = try TestSupport.makeTempDirectory()
        let fm = FileManager.default
        // Exercise just the bundle operations. No guest launch, identity setup or host keychain access.
        let guest = try String(contentsOf: root.appendingPathComponent("Scripts/ui-test-guest.sh"), encoding: .utf8)
        let start = try #require(guest.range(of: "APP=\"$PWD/Debug/")).lowerBound
        let end = try #require(guest.range(of: "ONLY_TESTING=()")).lowerBound
        let process = Process()
        process.currentDirectoryURL = home
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.environment = ["PATH": home.path, "FAIL": failure, "KEYCHAIN": "isolated"]
        for command in ["mktemp", "ditto", "rm"] {
            try fm.createSymbolicLink(
                atPath: home.appendingPathComponent(command).path,
                withDestinationPath: command == "rm" ? "/bin/rm" : "/usr/bin/" + command)
        }
        for name in ["QuickReplyUITestApp", "QuickReplyUITests-Runner"] {
            let bundle = home.appendingPathComponent("Debug/\(name).app")
            try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: bundle.appendingPathComponent("fixture"))
        }
        process.arguments = [
            "-eu", "-c",
            #"""
            codesign() {
                local bundle="${!#}" target
                target=$(<"$bundle/fixture")
                if [[ "$bundle" != "$APP" && "$bundle" != "$RUNNER" ]]; then
                    [[ "$target" == QuickReplyUITestApp ]] || exit 10
                    target=probe
                fi
                if [[ "$1" == --force ]]; then
                    [[ "$*" == *'--keychain isolated --sign QuickReply Self-Signed '* ]] || exit 11
                    echo "sign $target"
                    [[ "$FAIL:$target" != sign:probe ]] || exit 12
                    : > "$bundle/signed"
                else
                    [[ "$1 $2" == '--verify --strict' ]] || exit 13
                    if [[ -f "$bundle/signed" ]]; then
                        echo "verify $target"
                        [[ "$FAIL:$target" != verify:probe ]] || exit 14
                    fi
                fi
            }
            \#(guest[start..<end])
            """#,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let calls = output.split(separator: "\n").filter { $0.hasPrefix("sign ") || $0.hasPrefix("verify ") }
        var expected = ["sign probe"]
        if failure != "sign" { expected.append("verify probe") }
        if failure == "success" {
            expected += ["sign QuickReplyUITestApp", "verify QuickReplyUITestApp"]
            expected += ["sign QuickReplyUITests-Runner", "verify QuickReplyUITests-Runner"]
        }
        #expect(
            process.terminationStatus == (failure == "success" ? 0 : (failure == "sign" ? 12 : 14)),
            Comment(rawValue: output))
        #expect(calls.map(String.init) == expected)
        #expect(try fm.contentsOfDirectory(atPath: home.path).allSatisfy { !$0.hasPrefix("signing-probe.") })
    }

    @Test func listsAndFiltersExistingTestsWithoutLaunchingTheVM() throws {
        let home = try TestSupport.makeTempDirectory()
        let (status, output) = try run("ui-test.sh", ["--list"], home: home)
        try #require(status == 0, Comment(rawValue: output))
        let all = output.split(separator: "\n")
        #expect(all.count >= 55)
        #expect(Set(all).count == all.count)
        for name in [
            "testPeekFavoriteFilterShowsFavoritesOnly", "QuickReplyUITests/testPeekFavoriteFilterShowsFavoritesOnly",
            "QuickReplyUITests/QuickReplyUITests/testPeekFavoriteFilterShowsFavoritesOnly",
        ] {
            let (code, filtered) = try run("ui-test.sh", ["--list", name], home: home)
            #expect(code == 0)
            #expect(filtered == "QuickReplyUITests/QuickReplyUITests/testPeekFavoriteFilterShowsFavoritesOnly\n")
        }
        let (invalid, _) = try run("ui-test.sh", ["--list", "testDoesNotExist"], home: home)
        #expect(invalid != 0)
    }

    @Test func onlyVirtualHardwareWithAnIsolatedSupportDirectoryCanLaunch() {
        let folder = "/tmp/CaCrQuickReply-UITests-\(getuid())/QuickReplyUITest-\(UUID().uuidString)"
        #expect(UITestHost.allowsLaunch(model: "VirtualMac2,1", support: folder))
        #expect(UITestHost.allowsLaunch(model: "VirtualMac2,1", support: folder + "/phrases.json"))
        for model in ["", "Mac16,10", "VirtualMac", "VirtualMac1,1-Mac"] {
            #expect(!UITestHost.allowsLaunch(model: model, support: folder))
        }
        for path in [nil, "", "/tmp", folder + "/../other", folder + "/private", "/Users/me/Library"] {
            #expect(!UITestHost.allowsLaunch(model: "VirtualMac2,1", support: path))
        }
    }

    private func writeUIReport(
        in home: URL, nodes: [[String: Any]], firstAttempt: [[String: Any]]? = nil
    ) throws {
        let name = "QuickReplyUITests/QuickReplyUITests/testExample"
        try JSONEncoder().encode([name]).write(to: home.appendingPathComponent("expected.json"))
        let report = try JSONSerialization.data(withJSONObject: ["testNodes": nodes])
        try report.write(to: home.appendingPathComponent("tests.json"))
        try Data(#"{"status":"succeeded","warningCount":0}"#.utf8).write(to: home.appendingPathComponent("build.json"))
        try Data(#"{"subsections":[]}"#.utf8).write(to: home.appendingPathComponent("build-log.json"))
        try Data("guest".utf8).write(to: home.appendingPathComponent("guest.log"))
        let previous = try firstAttempt.map { try JSONSerialization.data(withJSONObject: ["testNodes": $0]) }
        for (index, tree) in [previous, report].compactMap({ $0 }).enumerated() {
            let attempt = index + 1
            try tree.write(to: home.appendingPathComponent("attempt-\(attempt).json"))
            for log in ["run", "console"] {
                try Data("complete".utf8).write(to: home.appendingPathComponent("\(log)-\(attempt).log"))
            }
            let bundle = home.appendingPathComponent("tests-\(attempt).xcresult")
            try FileManager.default.createDirectory(
                at: bundle.appendingPathComponent("Data"), withIntermediateDirectories: true)
            try Data("metadata".utf8).write(to: bundle.appendingPathComponent("Info.plist"))
            try Data("record".utf8).write(to: bundle.appendingPathComponent("Data/record"))
        }
    }

    @Test(arguments: [
        "expected.json", "build.json", "build-log.json", "guest.log", "tests.json",
        "attempt-1.json", "run-1.log", "console-1.log", "tests-1.xcresult",
        "attempt-2.json", "run-2.log", "console-2.log", "tests-2.xcresult",
        "tests-1.xcresult/Info.plist", "tests-2.xcresult/Data",
    ])
    func incompleteUIReportCannotPass(_ missing: String) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let test = ["nodeType": "Test Case", "name": "testExample()", "result": "Passed"]
        try writeUIReport(in: home, nodes: [test], firstAttempt: [])
        try FileManager.default.removeItem(at: home.appendingPathComponent(missing))
        let (code, log) = try run("ui-results.py", [home.path, "0"], home: home)
        #expect(code == 1, Comment(rawValue: log))
        let data = try Data(contentsOf: home.appendingPathComponent("summary.json"))
        let result = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(result["artifactErrors"] as? [String] == [missing], Comment(rawValue: log))
    }

    @Test(arguments: [
        ("console-1.log", ""), ("build-log.json", "{"), ("tests.json", "{"), ("attempt-1.json", "{"),
        ("tests.json", #"{"testNodes":[]}"#),
    ])
    func emptyOrInvalidUIReportCannotPass(_ file: String, _ contents: String) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let test = ["nodeType": "Test Case", "name": "testExample()", "result": "Passed"]
        try writeUIReport(in: home, nodes: [test])
        try Data(contents.utf8).write(to: home.appendingPathComponent(file))
        let (code, log) = try run("ui-results.py", [home.path, "0"], home: home)
        #expect(code == 1 && log.contains(file), Comment(rawValue: log))
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("summary.json").path))
    }

    @Test(arguments: [
        ("Passed", 0, 0), ("Skipped", 0, 3), ("Failed", 0, 1), ("unknown", 0, 1),
        ("missing", 0, 1), ("duplicate", 0, 1), ("Passed", 65, 1),
    ])
    func enforcesCompleteResults(result: String, build: Int, expected: Int) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let test = [
            "nodeType": "Test Case", "name": "testExample()", "result": result == "duplicate" ? "Passed" : result,
        ]
        let count = result == "missing" ? 0 : (result == "duplicate" ? 2 : 1)
        let suite: [String: Any] = [
            "nodeType": "Test Suite", "name": "QuickReplyUITests", "children": Array(repeating: test, count: count),
        ]
        try writeUIReport(in: home, nodes: [suite])
        let (code, log) = try run("ui-results.py", [home.path, String(build)], home: home)
        #expect(code == expected, Comment(rawValue: log))
        if expected != 0 { #expect(log.contains("testExample") || build != 0) }
    }

    @Test(arguments: [([], []), (["first"], []), (["both"], ["both", "last"])])
    func retryCannotReplaceAnExecutedCaseOrItsWarnings(first: [String], last: [String]) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let name = "QuickReplyUITests/QuickReplyUITests/testExample"
        func test(_ outcome: String, _ issues: [String]) -> [String: Any] {
            [
                "nodeType": "Test Case", "name": "testExample()", "result": outcome,
                "children": issues.map { ["nodeType": "Runtime Warning", "name": $0] },
            ]
        }
        try writeUIReport(in: home, nodes: [test("Passed", last)], firstAttempt: [test("Failed", first)])
        let (code, log) = try run("ui-results.py", [home.path, "0"], home: home)
        #expect(code == 1 && log.contains("attempt-1.json"), Comment(rawValue: log))
        let data = try Data(contentsOf: home.appendingPathComponent("summary.json"))
        let result = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(result["passed"] as? [String] == [name])
        let warnings = try #require(result["warnings"] as? [String: [String]])
        #expect(warnings[name, default: []] == first + last.filter { !first.contains($0) })
    }

    @Test(arguments: [nil, "Passed", "Failed", "Skipped"] as [String?])
    func onlyAnEmptyFirstAttemptCanBeRetried(_ outcome: String?) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let test = ["nodeType": "Test Case", "name": "testExample()", "result": "Passed"]
        let first = outcome.map { [test.merging(["result": $0]) { _, new in new }] } ?? []
        try writeUIReport(in: home, nodes: [test], firstAttempt: first)
        let (code, log) = try run("ui-results.py", [home.path, "0"], home: home)
        #expect(code == (outcome == nil ? 0 : 1), Comment(rawValue: log))
    }

    @Test func runtimeWarningsFailEvenWhenXcodeMarksTheCasePassed() throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let result: [String: Any] = [
            "nodeType": "Test Case", "name": "testExample()", "result": "Passed",
            "children": [["nodeType": "Runtime Warning", "name": "Conflicting constraints detected"]],
        ]
        try writeUIReport(in: home, nodes: [result])
        let (code, log) = try run("ui-results.py", [home.path, "0"], home: home)
        #expect(code != 0)
        #expect(log.contains("Conflicting constraints detected"))
    }

    @Test(arguments: ["guest.log", "build.json", "console-1.log", "console-2.log", "build-log.json"])
    func warningsOutsideTheTestTreeFailAcceptance(source: String) throws {
        let home = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let test = ["nodeType": "Test Case", "name": "testExample()", "result": "Passed"]
        try writeUIReport(in: home, nodes: [test], firstAttempt: source == "console-2.log" ? [] : nil)
        let issue: String
        switch source {
        case "build-log.json": issue = "warning: Metadata extraction skipped, no AppIntents.framework dependency found"
        case "console-1.log": issue = "[Window] Warning: cannot make key"
        case "console-2.log": issue = "[WarnOnce] It's not legal to call -layoutSubtreeIfNeeded"
        default: issue = "ld: warning: duplicate -rpath"
        }
        let data: Data
        if source.hasSuffix(".log") {
            data = Data(issue.utf8)
        } else if source == "build-log.json" {
            let command = ["commandInvocationDetails": ["emittedOutput": "Starting extraction\n" + issue]]
            data = try JSONSerialization.data(withJSONObject: ["subsections": [["subsections": [command]]]])
        } else {
            data = try JSONSerialization.data(withJSONObject: ["warningCount": 1, "warnings": [["message": issue]]])
        }
        try data.write(to: home.appendingPathComponent(source))
        let (code, output) = try run("ui-results.py", [home.path, "0"], home: home)
        #expect(code != 0)
        #expect(output.contains(issue))
        let summary = try Data(contentsOf: home.appendingPathComponent("summary.json"))
        let result = try #require(try JSONSerialization.jsonObject(with: summary) as? [String: Any])
        #expect(result["exitCode"] as? Int == Int(code))
    }

    @Test(arguments: [
        "AuthKey.p8", "App.P8", "signing.cer", "Dev.provisionprofile", "profile.MOBILEPROVISION",
        "secrets.json", "Credentials.JSON", "ID_RSA", "id_ED25519", "test.key", "cert.p12", ".env",
    ])
    func sharedRunnerRejectsCredentialNamesBeforeQueueing(name: String) throws {
        let home = try TestSupport.makeTempDirectory()
        let inputs = home.appendingPathComponent("inputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        try Data().write(to: inputs.appendingPathComponent(name))
        try Data("exit 0".utf8).write(to: home.appendingPathComponent("check.sh"))
        for input in ["inputs/" + name, "inputs"] {
            let (code, log) = try run(
                "macos_test_vm.py", ["run", "--project", "sample", "--script", "check.sh", "--input", input], home: home
            )
            #expect(code != 0)
            #expect(log.contains("禁止传输") && log.contains(name), Comment(rawValue: log))
            #expect(!FileManager.default.fileExists(atPath: vmDirectory(home).appendingPathComponent("run.lock").path))
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".build").path))
        }
    }

    @Test func sharedRunnerRejectsInvalidNamespacesAndUnlistedSecrets() throws {
        let home = try TestSupport.makeTempDirectory()
        let script = home.appendingPathComponent("check.sh")
        try Data("exit 0".utf8).write(to: script)
        try Data().write(to: home.appendingPathComponent(".env"))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("link"), withDestinationURL: script)
        for (project, input) in [("../escape", "check.sh"), ("sample", ".env"), ("sample", "link"), ("sample", ".")] {
            let (code, log) = try run(
                "macos_test_vm.py", ["run", "--project", project, "--script", "check.sh", "--input", input], home: home)
            #expect(code != 0)
            #expect(log.contains("无效") || log.contains("禁止"), Comment(rawValue: log))
        }
    }

    @Test func activeVirtualMachineIsNeverReusedOrStopped() throws {
        let home = try TestSupport.makeTempDirectory()
        let tools = vmDirectory(home).appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let stub = tools.appendingPathComponent("tart")
        try """
        #!/bin/sh
        echo "$1" >> "$HOME/commands"
        echo changed > "$HOME/check.sh"
        tar -xOf "$HOME"/.build/macos-tests/sample/*/tmp*/source.tar check.sh > "$HOME/snapshot"
        printf '%s\\n' '{"Running":true,"State":"running"}'
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        // A different task may edit the worktree while this one waits for the VM.
        try Data("original".utf8).write(to: home.appendingPathComponent("check.sh"))
        let (code, message) = try run(
            "macos_test_vm.py", ["run", "--project", "sample", "--script", "check.sh"], home: home)
        #expect(try String(contentsOf: home.appendingPathComponent("snapshot"), encoding: .utf8) == "original")
        #expect(code != 0)
        #expect(message.contains("已在运行"))
        #expect(try String(contentsOf: home.appendingPathComponent("commands"), encoding: .utf8) == "get\n")
    }

    @Test(arguments: ["passed", "bootRetry", "testFailure", "wrongMachine", "invalidArchive"])
    func dispatchesOnlyToAnOwnedHeadlessSession(scenario: String) throws {
        let home = try TestSupport.makeTempDirectory()
        let tools = vmDirectory(home).appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let stub = tools.appendingPathComponent("tart")
        let scheduler = home.appendingPathComponent("cacr-build")
        try #"""
        #!/bin/bash
        set -eu
        [[ $1 != active ]] || exit 1
        [[ "$1 $2 $3 $4" == "run --wait 10800 --" && "$5" == /*/Scripts/ui-test-build.sh ]] || exit 2
        cd "$(dirname "$5")/.."
        shasum -a 256 -c source.sha256 >/dev/null
        test -s Sources/QuickReply/App/UITestHost.swift && test -s UITests/Tests/QuickReplyUITests.swift || exit 3
        pwd -P > "$HOME/frozen-path"
        cd "$HOME"
        mkdir -p inputs/Scripts
        echo '{"status":"succeeded","warningCount":0}' > build.json
        echo '{"subsections":[]}' > build-log.json
        cd inputs
        touch tests.tgz Scripts/ui-test-guest.sh Scripts/setup-signing.sh Scripts/ui-results.py
        shasum -a 256 tests.tgz Scripts/ui-test-guest.sh Scripts/setup-signing.sh Scripts/ui-results.py > tests.sha256
        pwd -P
        """#.write(to: scheduler, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scheduler.path)
        // Simulate the virtual socket and a running VM, without access to the actual VM directory.
        try #"""
        #!/bin/bash
        set -eu
        cd "$HOME"
        echo "$*" >> commands
        case "$1" in
            get) echo '{"Running":false,"State":"stopped"}' ;;
            run)
                if [[ "\#(scenario)" == bootRetry && ! -e attempted ]]; then
                    touch attempted
                    echo 'Error Domain=VZErrorDomain Code=1 "The virtual machine failed to start."' >&2
                    exit 1
                fi
                echo "$$" > pid
                mkfifo waiting
                read -t 30 -r line <> waiting
                ;;
            stop) kill "$(cat pid)" ;;
            exec)
                case "$*" in
                    *sysctl*) [[ -f pid ]] || exit 1; echo "\#(scenario == "wrongMachine" ? "Mac16,10" : "VirtualMac2,1")" ;;
                    *mktemp*) echo /tmp/macos-tests.cacrquickreply.TEST42 ;;
                    *-xf*) tar -tf - > transferred-files ;;
                    *ui-test-guest.sh*) exit \#(scenario == "testFailure" ? 65 : 0) ;;
                    *-cf*)
                        mkdir -p results/tests-1.xcresult/Data
                        echo metadata > results/tests-1.xcresult/Info.plist
                        echo record > results/tests-1.xcresult/Data/record
                        for log in guest run-1 console-1; do echo complete > "results/$log.log"; done
                        echo '{"testNodes":[{"nodeType":"Test Case","name":"testStatusItemTogglesPanelClosed()","result":"Passed"}]}' > results/tests.json
                        cp results/tests.json results/attempt-1.json
                        if [[ "\#(scenario)" == invalidArchive ]]; then ln -s /tmp results/link; fi
                        COPYFILE_DISABLE=1 tar -C results -cf - .
                        ;;
                    */bin/rm*) ;;
                    *) exit 8 ;;
                esac ;;
            *) exit 9 ;;
        esac
        """#.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let (code, log) = try run("ui-test.sh", ["testStatusItemTogglesPanelClosed"], home: home)
        #expect(code == (["passed", "bootRetry"].contains(scenario) ? 0 : 1), Comment(rawValue: log))
        let frozen = try String(contentsOf: home.appendingPathComponent("frozen-path"), encoding: .utf8)
        #expect(!FileManager.default.fileExists(atPath: frozen.trimmingCharacters(in: .whitespacesAndNewlines)))
        let commands = try String(contentsOf: home.appendingPathComponent("commands"), encoding: .utf8)
        #expect(commands.contains("run macos-test-runner --no-graphics --no-clipboard --no-audio --no-usb-accessories"))
        #expect(!commands.contains("--vnc"))
        #expect(!commands.contains("macos-test-runner-2"))
        #expect(FileManager.default.fileExists(atPath: vmDirectory(home).appendingPathComponent("run.lock").path))
        #expect(!FileManager.default.fileExists(atPath: vmDirectory(home).appendingPathComponent("run-2.lock").path))
        #expect(commands.contains("stop macos-test-runner"))
        let attempts = commands.split(separator: "\n").filter { $0.hasPrefix("run macos-test-runner ") }
        #expect(attempts.count == (scenario == "bootRetry" ? 2 : 1))
        if scenario != "wrongMachine" {
            #expect(commands.contains("/tmp/macos-tests.cacrquickreply.XXXXXXXX"))
            #expect(commands.contains("MACOS_TEST_PROJECT=cacrquickreply MACOS_TEST_RUNNER=macos-test-runner "))
        }
        if scenario == "wrongMachine" {
            #expect(!commands.contains("mktemp"))
            return
        }
        #expect(
            commands.contains("ui-test-guest.sh QuickReplyUITests/QuickReplyUITests/testStatusItemTogglesPanelClosed"))
        let inputs = try String(contentsOf: home.appendingPathComponent("transferred-files"), encoding: .utf8)
        #expect(
            Set(inputs.split(separator: "\n").map(String.init))
                == [
                    "tests.tgz", "tests.sha256", "Scripts/ui-test-guest.sh", "Scripts/setup-signing.sh",
                    "Scripts/ui-results.py",
                ])
        #expect(!inputs.contains("xcodegen") && !inputs.contains(".swift") && !inputs.contains("Package.resolved"))
        #expect(!inputs.contains(".keychain") && !inputs.contains(".p12") && !inputs.contains("signing.key"))
        #expect(!inputs.contains(".git") && !inputs.contains(".build") && !inputs.contains("phrases.json"))
        let folder = home.appendingPathComponent("output")
        let out = try #require(
            FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("summary.json").path))
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("link").path))
    }
}
