// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QuickReply",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.0.0"),
        .package(url: "https://github.com/CoreOffice/CoreXLSX", from: "0.14.2"),
        .package(url: "https://github.com/pointfreeco/combine-schedulers", from: "1.0.0"),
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
            ],
            path: "Sources/QuickReply"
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
