// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QuickReply",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.0.0"),
    ],
    targets: [
        .target(
            name: "QuickReplyCore",
            path: "Sources/QuickReplyCore"
        ),
        .executableTarget(
            name: "QuickReply",
            dependencies: [
                "QuickReplyCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ],
            path: "Sources/QuickReply"
        ),
        .testTarget(
            name: "QuickReplyCoreTests",
            dependencies: ["QuickReplyCore"],
            path: "Tests/QuickReplyCoreTests"
        ),
        .testTarget(
            name: "QuickReplyAppTests",
            dependencies: ["QuickReply"],
            path: "Tests/QuickReplyAppTests"
        ),
    ]
)
