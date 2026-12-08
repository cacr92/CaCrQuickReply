// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QuickReply",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "QuickReplyCore",
            path: "Sources/QuickReplyCore"
        ),
        .executableTarget(
            name: "QuickReply",
            dependencies: ["QuickReplyCore"],
            path: "Sources/QuickReply"
        ),
        .testTarget(
            name: "QuickReplyCoreTests",
            dependencies: ["QuickReplyCore"],
            path: "Tests/QuickReplyCoreTests"
        ),
    ]
)
