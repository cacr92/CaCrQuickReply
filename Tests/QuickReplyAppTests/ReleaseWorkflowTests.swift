import Foundation
import Testing

struct ReleaseWorkflowTests {
    // Use the system YAML parser without adding a package to the app's dependency graph.
    private func workflow(_ name: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent(".github/workflows/\(name).yml")
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        process.arguments = [
            "-ryaml", "-rjson", "-e",
            """
            workflow = YAML.safe_load(File.read(ARGV.first))
            # YAML 1.1 treats the unquoted key "on" as true.
            workflow["on"] ||= workflow.delete(true)
            print JSON.generate(workflow)
            """, file.path,
        ]
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func jobNeeds(_ job: [String: Any]) -> [String] {
        job["needs"] as? [String] ?? (job["needs"] as? String).map { [$0] } ?? []
    }

    @Test func releaseSelectsThePinnedToolchainBeforeBuildingOrImportingKeys() throws {
        let jobs = try #require(workflow("release")["jobs"] as? [String: [String: Any]])
        let config = try #require(jobs["release"])
        #expect(config["runs-on"] as? String == "xcode-27")
        let steps = try #require(config["steps"] as? [[String: Any]])
        #expect(steps.first?["uses"] as? String != nil)
        #expect(steps.dropFirst().first?["run"] as? String == "./Scripts/ci-toolchain.sh")
    }

    @Test(arguments: ["matching", "wrongBuild", "wrongSwift", "wrongSDK", "wrongArch"])
    func ciExportsOnlyTheVerifiedDeveloperDirectory(_ scenario: String) throws {
        let dir = try TestSupport.makeTempDirectory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let output = dir.appendingPathComponent("env")
        let tool = """
            #!/bin/bash
            set -eu
            [[ "$DEVELOPER_DIR" == /Applications/Xcode_27.3.app/Contents/Developer ]] || exit 2
            case "${0##*/} $*" in
                'uname -m') echo "$ARCH" ;;
                'xcodebuild -version') printf 'Xcode 27.3\\nBuild version %s\\n' "$BUILD" ;;
                'xcrun swiftc --version') echo "Apple Swift version $SWIFT_VERSION (test)" ;;
                'xcrun --sdk macosx --show-sdk-version') echo "$SDK" ;;
                *) exit 2 ;;
            esac
            """
        for name in ["uname", "xcodebuild", "xcrun"] {
            let url = dir.appendingPathComponent(name)
            try tool.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        let process = Process()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        process.executableURL = root.appendingPathComponent("Scripts/ci-toolchain.sh")
        process.environment = [
            "PATH": "\(dir.path):/usr/bin:/bin", "GITHUB_ACTIONS": "true", "GITHUB_ENV": output.path,
            "ARCH": scenario == "wrongArch" ? "x86_64" : "arm64",
            "BUILD": scenario == "wrongBuild" ? "27A9275" : "27C47",
            "SWIFT_VERSION": scenario == "wrongSwift" ? "6.4.40" : "6.4.4",
            "SDK": scenario == "wrongSDK" ? "27.0" : "27.3",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect((process.terminationStatus == 0) == (scenario == "matching"))
        if scenario == "matching" {
            #expect(
                try String(contentsOf: output, encoding: .utf8)
                    == "DEVELOPER_DIR=/Applications/Xcode_27.3.app/Contents/Developer\n")
        } else {
            #expect(!fm.fileExists(atPath: output.path))
        }
    }

    @Test func remoteWorkflowsDoNotRepeatLocalTestingOrQualityChecks() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let workflows = root.appendingPathComponent(".github/workflows")
        let files = try FileManager.default.contentsOfDirectory(atPath: workflows.path).sorted()
        #expect(files == ["release.yml"])

        let flow = try workflow("release")
        let jobs = try #require(flow["jobs"] as? [String: [String: Any]])
        #expect(Set(jobs.keys) == ["check", "release"])
        let release = try #require(jobs["release"])
        #expect(jobNeeds(release) == ["check"])
        let steps = try #require(release["steps"] as? [[String: Any]])
        let commands = steps.compactMap { $0["run"] as? String }
        #expect(commands.contains("./Scripts/package.sh"))
        for command in commands {
            for forbidden in ["check.sh", "swift test", "xcodebuild test", "--diagnostic", "--coverage", "ui-test.sh"] {
                #expect(!command.contains(forbidden), "远程发布不应运行本地验证：\(forbidden)")
            }
        }
        let actionSteps = steps.compactMap { $0["uses"] as? String }
        #expect(actionSteps.count == 1)
        #expect(actionSteps.first?.hasPrefix("actions/checkout@") == true)
    }

    @Test func onlyReleaseListensForVersionFilePushesToMain() throws {
        let flow = try workflow("release")
        let release = try #require(flow["on"] as? [String: Any])
        #expect(Set(release.keys) == ["push", "workflow_dispatch"])
        let push = try #require(release["push"] as? [String: [String]])
        #expect(push == ["branches": ["main"], "paths": ["Resources/Info.plist"]])

        let jobs = try #require(flow["jobs"] as? [String: [String: Any]])
        #expect(jobs["verify"] == nil)
        #expect(jobNeeds(try #require(jobs["release"])) == ["check"])
        #expect(jobs["release"]?["if"] as? String == "needs.check.outputs.version != ''")
    }

    @Test func feedAndReleaseUseTheSamePackagedZip() throws {
        let jobs = try #require(workflow("release")["jobs"] as? [String: [String: Any]])
        let steps = try #require(jobs["release"]?["steps"] as? [[String: Any]])
        let package = try #require(steps.first { $0["run"] as? String == "./Scripts/package.sh" })
        let id = try #require(package["id"] as? String)
        let feed = try #require(steps.first { $0["name"] as? String == "Generate appcast" })
        let publish = try #require(steps.first { $0["name"] as? String == "Publish release" })
        for step in [feed, publish] {
            let env = try #require(step["env"] as? [String: String])
            #expect(env["UPDATE_ZIP"] == "${{ steps.\(id).outputs.zip }}")
        }
        #expect((publish["env"] as? [String: String])?["INSTALLER_DMG"] == "${{ steps.\(id).outputs.dmg }}")
        let script = try #require(feed["run"] as? String)
        #expect(script.contains(#"cp "$UPDATE_ZIP" "$FEED/""#))
    }

    @Test(arguments: ["absent", "matching", "annotated", "different", "lookup-failed", "push-conflict"])
    func releaseOnlyUsesTheBuiltCommit(_ scenario: String) throws {
        let jobs = try #require(workflow("release")["jobs"] as? [String: [String: Any]])
        let steps = try #require(jobs["release"]?["steps"] as? [[String: Any]])
        let script = try #require(steps.first { $0["name"] as? String == "Publish release" }?["run"] as? String)
        let dir = try TestSupport.makeTempDirectory()
        let base = "dist/CaCrQuickReply-1.2.3-macOS-arm64"
        let process = Process()
        process.currentDirectoryURL = dir
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.environment = [
            "PATH": dir.path, "TAG": "v1.2.3", "GITHUB_SHA": "built", "VERSION": "1.2.3", "CASE": scenario,
            "INSTALLER_DMG": base + ".dmg", "UPDATE_ZIP": base + ".zip",
        ]
        process.arguments = [
            "-ec",
            """
            git() {
                case "$*" in
                    'ls-remote --refs origin refs/tags/v1.2.3')
                        case "$CASE" in
                            lookup-failed) return 1 ;;
                            absent|push-conflict) return 0 ;;
                            *) echo "$CASE refs/tags/v1.2.3" ;;
                        esac ;;
                    'push origin built:refs/tags/v1.2.3') [ "$CASE" = absent ] && echo created > created ;;
                    'fetch --no-tags origin refs/tags/v1.2.3') echo fetched > fetched ;;
                    'rev-parse FETCH_HEAD^{commit}')
                        [ -f fetched ] || return 1
                        if [ "$CASE" = different ]; then echo other; else echo built; fi ;;
                    *) return 1 ;;
                esac
            }
            gh() { echo "$*" > published; }
            \(script)
            """,
        ]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let publish = ["absent", "matching", "annotated"].contains(scenario)
        let published = dir.appendingPathComponent("published")
        #expect((process.terminationStatus == 0) == publish)
        #expect(FileManager.default.fileExists(atPath: published.path) == publish)
        #expect(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("created").path) == (scenario == "absent")
        )
        if publish {
            let arguments = try String(contentsOf: published, encoding: .utf8)
            #expect(arguments.hasPrefix("release create v1.2.3 "))
            #expect(arguments.contains("\(base).dmg \(base).zip dist/appcast.xml "))
            #expect(arguments.contains("--verify-tag"))
            #expect(arguments.contains("--target built"))
        }
    }

    @Test func uiTestProjectMatchesSwiftPackageAndLockfile() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.currentDirectoryURL = root
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        process.arguments = ["Scripts/check-ui-dependencies.rb"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    // Only fixture tools are on PATH, including for scripts run in a child shell.
    private func signingFixture() throws -> URL {
        let dir = try TestSupport.makeTempDirectory()
        let tools = dir.appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: false)
        for path in [
            "/bin/cat", "/bin/mkdir", "/bin/chmod", "/bin/rm", "/bin/rmdir", "/usr/bin/mktemp", "/usr/bin/tr",
            "/usr/bin/sed", "/usr/bin/base64", "/usr/bin/grep",
        ] {
            try FileManager.default.createSymbolicLink(
                atPath: tools.appendingPathComponent((path as NSString).lastPathComponent).path,
                withDestinationPath: path)
        }
        let security = #"""
            #!/bin/bash
            case "$1" in
                find-identity) echo '1) dummy "QuickReply Self-Signed Backup"' ;;
                find-certificate) exit 0 ;;
                import) echo attempted > "$HOME/imported"; [ -f "$HOME/allow" ] || exit 31 ;;
                list-keychains)
                    if [ "$#" = 3 ]; then
                        echo '    "/Users/Example User/login.keychain-db"'
                        echo '    "/tmp/other.keychain-db"'
                    else
                        shift 4
                        printf '%s\n' "$@" >> "$HOME/search-list"
                    fi ;;
            esac
            """#
        let openssl = #"""
            #!/bin/bash
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    -keyout|-out) shift; echo fixture > "$1" ;;
                esac
                shift
            done
            """#
        for (name, script) in ["security": security, "openssl": openssl] {
            let executable = tools.appendingPathComponent(name)
            try script.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        return dir
    }

    private func runSigning(_ script: String, in dir: URL) throws -> Int32 {
        let process = Process()
        process.currentDirectoryURL = dir
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-eo", "pipefail", "-c", script]
        process.environment = [
            "PATH": dir.appendingPathComponent("tools").path, "HOME": dir.path, "TMPDIR": dir.path,
            "RUNNER_TEMP": dir.path, "CERT_P12": "ZHVtbXk=", "CERT_PASSWORD": "fixture",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func localSigningRejectsLookalikesAndCleansUpAfterFailedImport() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let setup = try String(contentsOf: root.appendingPathComponent("Scripts/setup-signing.sh"), encoding: .utf8)
        let dir = try signingFixture()
        #expect(try runSigning("set -- --check-only\n" + setup, in: dir) == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("imported").path))
        #expect(try runSigning(setup, in: dir) == 31)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("imported").path))
        let files = try FileManager.default.subpathsOfDirectory(atPath: dir.path)
        #expect(!files.contains { $0.hasSuffix(".p12") || $0.hasSuffix(".key") || $0.hasSuffix(".crt") })
    }

    @Test func releaseCleansImportFailureAndRestoresKeychainPaths() throws {
        let jobs = try #require(workflow("release")["jobs"] as? [String: [String: Any]])
        let steps = try #require(jobs["release"]?["steps"] as? [[String: Any]])
        let setup = try #require(
            steps.first { $0["name"] as? String == "Import self-signed identity" }?["run"] as? String)
        let cleanup = try #require(
            steps.first { $0["name"] as? String == "Clean up signing keychain" }?["run"] as? String)
        let dir = try signingFixture()
        #expect(try runSigning(setup, in: dir) == 31)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("identity.p12").path))
        #expect(try runSigning(cleanup, in: dir) == 0)
        let paths = try String(contentsOf: dir.appendingPathComponent("search-list"), encoding: .utf8)
        let original = "/Users/Example User/login.keychain-db\n/tmp/other.keychain-db\n"
        #expect(paths == original)

        let success = try signingFixture()
        try Data().write(to: success.appendingPathComponent("allow"))
        #expect(try runSigning(setup, in: success) == 0)
        #expect(!FileManager.default.fileExists(atPath: success.appendingPathComponent("identity.p12").path))
        let updated = try String(contentsOf: success.appendingPathComponent("search-list"), encoding: .utf8)
        #expect(updated == "\(success.path)/signing.keychain-db\n" + original)
        #expect(try runSigning(cleanup, in: success) == 0)
    }

    @Test(arguments: [
        "passed", "empty", "missing", "skipped", "failed", "timeout", "launch", "assertion",
        "noConsole", "appWarning", "runnerWarning", "retryWarning",
        "alreadyPassed", "alreadySkipped", "alreadyFailed", "started", "unreadable", "noTree", "noBundle",
    ])
    func uiRunnerChecksRequestedCasesAndOnlyRetriesLaunchFailures(_ scenario: String) throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Scripts/ui-test-guest.sh"), encoding: .utf8)
        let start = try #require(script.range(of: "run_ui_tests() {")?.lowerBound)
        let dir = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let process = Process()
        process.currentDirectoryURL = dir
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.environment = [
            "PATH": "/usr/bin:/bin", "CASE": scenario,
            "VERIFY": root.appendingPathComponent("Scripts/ui-results.py").path,
        ]
        process.arguments = [
            "-euo", "pipefail", "-c",
            #"""
            RESULTS="$PWD"
            mkdir Scripts
            cp "$VERIFY" Scripts/ui-results.py
            PACKAGES=(-skipPackageUpdates)
            echo '["QuickReplyUITests/QuickReplyUITests/testWanted"]' > expected.json
            echo '{"status":"succeeded","warningCount":0}' > build.json
            echo '{"subsections":[]}' > build-log.json
            echo guest > guest.log
            LSREGISTER=true
            APP=fake DERIVED=fake
            ONLY_TESTING=("-only-testing:QuickReplyUITests/QuickReplyUITests/testWanted")
            xcodebuild() {
                mkdir -p "$BUNDLE/Data"
                echo metadata > "$BUNDLE/Info.plist"
                echo record > "$BUNDLE/Data/record"
                if [ ! -e ran ]; then
                    echo first > ran
                    case "$CASE" in
                        alreadyPassed|alreadySkipped|alreadyFailed|launch|retryWarning|unreadable|noTree)
                            echo 'test runner failed to launch'; return 65 ;;
                        started) echo "Test Case 'testWanted' started."; echo 'failed to launch application'; return 65 ;;
                        noBundle) mv "$BUNDLE" absent; echo 'test runner failed to launch'; return 65 ;;
                        assertion) echo 'XCTAssert failed: Failed to launch'; return 65 ;;
                        timeout) echo 'timed out while waiting for toolbar'; return 65 ;;
                    esac
                else
                    echo second >> ran
                fi
                echo 'test executed'
            }
            xcrun() {
                if [[ "$2 $3" == "export diagnostics" ]]; then
                    local logs="$7/host/session/launch"
                    mkdir -p "$logs"
                    local app="$logs/StandardOutputAndStandardError-com.cacr92.quickreply.uitest.txt"
                    local runner="$logs/StandardOutputAndStandardError.txt"
                    echo app > "$app"
                    if [[ "$CASE" == noConsole ]]; then return 0; fi
                    echo runner > "$runner"
                    if [[ "$CASE" == appWarning || ( "$CASE" == retryWarning && "$attempt" == 1 ) ]]; then
                        echo '[WarnOnce] layout recursion' >> "$app"
                    fi
                    if [[ "$CASE" == runnerWarning ]]; then echo 'Warning: invalid focus' >> "$runner"; fi
                    return 0
                fi
                local result=Passed name=testWanted
                if [[ $attempt == 1 ]]; then
                    case "$CASE" in
                        launch|retryWarning|started) echo '{"testNodes":[]}'; return ;;
                        alreadySkipped) result=Skipped ;;
                        alreadyFailed) result=Failed ;;
                        unreadable) echo '{'; return ;;
                        noTree) echo '{}'; return ;;
                    esac
                fi
                case "$CASE" in
                    empty) echo '{"testNodes":[]}'; return ;;
                    failed) result=Failed ;;
                    skipped) result=Skipped ;;
                    missing) name=testOther ;;
                esac
                echo '{"testNodes":[{"nodeType":"Test Suite","children":[{"nodeType":"Test Case","nodeIdentifier":"QuickReplyUITests/'"$name"'()","result":"'"$result"'"}]}]}'
            }
            rc=0
            (
            \#(script[start...])
            ) || rc=$?
            "$VERIFY" "$RESULTS" "$rc"
            """#,
        ]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let diagnostics = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let attempts = try String(contentsOf: dir.appendingPathComponent("ran"), encoding: .utf8)
        #expect((process.terminationStatus == 0) == ["passed", "launch"].contains(scenario), "\(diagnostics)")
        let retried = ["launch", "retryWarning"].contains(scenario)
        #expect(attempts == (retried ? "first\nsecond\n" : "first\n"))
        if retried {
            let first = try String(contentsOf: dir.appendingPathComponent("run-1.log"), encoding: .utf8)
            #expect(first.contains("test runner failed to launch"))
        }
    }

    @Test(arguments: [
        ("0.0.0", "0"), ("1.0.1", "1000001"), ("999.999.999", "999999999"),
        ("000000000000000000000001.00008.009", "1008009"),
        ("1.0", nil), ("1.-1.2", nil), ("1000.0.0", nil), ("1.01000.0", nil), ("1.0.1000", nil),
        ("18446744073709551617.0.1", nil), ("1.18446744073709551617.1", nil), ("1.0.18446744073709551617", nil),
    ])
    func localBuildAndReleaseAgreeOnVersionBounds(version: String, number: String?) throws {
        try versionGate(previous: "", current: version, latest: "", expected: number == nil ? .error : .publish)

        // Run only the real version conversion, without invoking signing or touching build products.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("build.sh"), encoding: .utf8)
        let start = try #require(script.range(of: "APP_VERSION=$("))
        let end = try #require(
            script.range(of: "cp \"Resources/AppIcon.icns\"", range: start.upperBound..<script.endIndex))
        let app = try TestSupport.makeTempDirectory()
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let file = contents.appendingPathComponent("Info.plist")
        let initial = ["CFBundleShortVersionString": version, "CFBundleVersion": "unchanged"]
        try PropertyListEncoder().encode(initial).write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-euc", String(script[start.lowerBound..<end.lowerBound])]
        process.currentDirectoryURL = app
        process.environment = ["APP": app.path, "PATH": "/usr/bin:/bin"]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let saved = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: file))
        #expect(process.terminationStatus == (number == nil ? 1 : 0))
        #expect(saved["CFBundleVersion"] == (number ?? "unchanged"))
        #expect(saved["CFBundleShortVersionString"] == version)
    }

    enum Outcome {
        case skip, publish, error
    }

    @Test(arguments: [
        ("1.0.1", "1.0.1", "v1.0.0", Outcome.skip),
        ("1.0.2", "1.0.1", "v1.0.0", Outcome.skip),
        ("1.0.0", "1.0.1", "v1.0.1", Outcome.skip),
        ("1.0.0", "1.0.1", "v1.1.0", Outcome.skip),
        ("1.0.9", "1.0.10", "v1.0.9", Outcome.publish),
        ("1.0.0", "1.0.1", "", Outcome.publish),
        ("", "1.0.1", "v1.0.1", Outcome.skip),
        ("", "1.0.1", "v1.0.0", Outcome.publish),
        ("1.0.0", "1.0.1", "api-error", Outcome.error),
        ("1.0.0", "1.0.1", "not-a-tag", Outcome.error),
        ("1.0.0", "1.0", "v1.0.0", Outcome.error),
        ("1.0.0", "1.0.1000", "v1.0.0", Outcome.error),
    ])
    func versionGate(previous: String, current: String, latest: String, expected: Outcome) throws {
        let jobs = try #require(workflow("release")["jobs"] as? [String: [String: Any]])
        let steps = try #require(jobs["check"]?["steps"] as? [[String: Any]])
        let script = try #require(steps.first { $0["id"] as? String == "version" }?["run"] as? String)
        let dir = try TestSupport.makeTempDirectory()
        let output = dir.appendingPathComponent("output")
        let gh = dir.appendingPathComponent("gh")
        // The version gate reads two immutable GitHub refs and the published tag.
        let stub = """
            #!/bin/sh
            case "$*" in
                api*ref=after*) cat current.plist ;;
                api*ref=before*) cat previous.plist ;;
                "release list"*) [ "$TAG" != "api-error" ] || exit 1; echo "$TAG" ;;
                *) exit 1 ;;
            esac
            """
        try stub.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        for (file, value) in ["previous.plist": previous, "current.plist": current] {
            let plist = try PropertyListEncoder().encode(["CFBundleShortVersionString": value])
            try plist.write(to: dir.appendingPathComponent(file))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script]
        process.currentDirectoryURL = dir
        process.environment = [
            "PATH": "\(dir.path):/bin:/usr/bin", "GH_REPO": "example/repo", "GITHUB_OUTPUT": output.path,
            "GITHUB_SHA": "after", "BEFORE": previous.isEmpty ? "" : "before", "TAG": latest,
            "GITHUB_EVENT_NAME": previous.isEmpty ? "workflow_dispatch" : "push",
        ]
        let log = Pipe()
        process.standardOutput = log
        process.standardError = log
        try Data().write(to: output)
        try process.run()
        let messages = String(decoding: log.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect((process.terminationStatus != 0) == (expected == .error), "Gate log: \(messages)")
        let result = try String(contentsOf: output, encoding: .utf8)
        #expect(result == (expected == .publish ? "version=\(current)\n" : ""), "Gate log: \(messages)")
    }
}
