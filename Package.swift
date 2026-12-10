// swift-tools-version: 5.9
// Root package stays in Swift 5 language mode; dependency manifests
// (combine-schedulers 1.2.2, KeyboardShortcuts 2.4) require a Swift 6.4 toolchain.
import PackageDescription

let package = Package(
    name: "CaCrQuickReply",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.0.0"),
        .package(url: "https://github.com/CoreOffice/CoreXLSX", from: "0.14.2"),
        .package(url: "https://github.com/pointfreeco/combine-schedulers", from: "1.0.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .target(
            name: "QuickReplyCore",
            dependencies: ["CoreXLSX"],
            path: "Sources/QuickReplyCore"
        ),
        .executableTarget(
            name: "QuickReply",
            dependencies: [
                "QuickReplyCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "CombineSchedulers", package: "combine-schedulers"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/QuickReply",
            // The framework is embedded in Contents/Frameworks by build.sh.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@loader_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "QuickReplyCoreTests",
            dependencies: ["QuickReplyCore"],
            path: "Tests/QuickReplyCoreTests",
            resources: [.copy("Fixtures")]
        ),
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
