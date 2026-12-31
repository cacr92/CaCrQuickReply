// swift-tools-version: 5.9
// Root package stays in Swift 5 language mode; dependency manifests
// (combine-schedulers 1.2.2, KeyboardShortcuts 3.1) require a Swift 6.4 toolchain.
import PackageDescription

// Only build.sh packages the app. Release-mode tests still require the injectable scheduler.
let distribution = Context.environment["QUICKREPLY_DISTRIBUTION"] == "1"

// Rename only our linked modules. Codable keys, Objective-C selectors and dependency ABIs stay intact.
func releaseSettings(abiName: String) -> [SwiftSetting] {
    var settings: [SwiftSetting] = [
        .unsafeFlags(
            ["-module-abi-name", abiName, "-Xfrontend", "-disable-reflection-names"],
            .when(configuration: .release))
    ]
    if distribution {
        settings.append(.define("QUICKREPLY_DISTRIBUTION", .when(configuration: .release)))
    }
    return settings
}

let package = Package(
    name: "CaCrQuickReply",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0"),
        .package(url: "https://github.com/CoreOffice/CoreXLSX", from: "0.14.2"),
        // Already in the graph through CoreXLSX; used to bound zip expansion.
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.21"),
        // Already in the graph through CoreXLSX; recovers inline rich-text runs CoreXLSX drops.
        .package(url: "https://github.com/maxdesiatov/XMLCoder.git", .upToNextMinor(from: "0.14.0")),
        .package(url: "https://github.com/pointfreeco/combine-schedulers", from: "1.0.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .target(
            name: "QuickReplyCore",
            dependencies: [
                "CoreXLSX",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "XMLCoder", package: "XMLCoder"),
            ],
            path: "Sources/QuickReplyCore",
            swiftSettings: releaseSettings(abiName: "K7t")
        ),
        .executableTarget(
            name: "QuickReply",
            dependencies: [
                "QuickReplyCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Sparkle", package: "Sparkle"),
            ] + (distribution ? [] : [.product(name: "CombineSchedulers", package: "combine-schedulers")]),
            path: "Sources/QuickReply",
            swiftSettings: releaseSettings(abiName: "X4n"),
            // The framework is embedded in Contents/Frameworks by build.sh.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .executableTarget(
            name: "QuickReplyBenchmarks",
            dependencies: ["QuickReplyCore"],
            path: "Tests/QuickReplyBenchmarks"
        ),
        .testTarget(
            name: "QuickReplyCoreTests",
            dependencies: [
                "QuickReplyCore", "QuickReplyBenchmarks",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            path: "Tests/QuickReplyCoreTests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "QuickReplyMenuTests", dependencies: ["QuickReply"]),
        .testTarget(
            name: "QuickReplyAppTests",
            dependencies: [
                "QuickReply",
                .product(name: "CombineSchedulers", package: "combine-schedulers"),
            ],
            path: "Tests/QuickReplyAppTests"
        ),
    ]
)
