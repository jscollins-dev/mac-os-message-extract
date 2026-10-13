// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MessageExtract",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MessageExtract",
            path: "Sources/MessageExtract",
            resources: [.process("Assets.xcassets")]
        ),
        .testTarget(
            name: "MessageExtractTests",
            dependencies: ["MessageExtract"],
            path: "Tests/MessageExtractTests"
        )
    ]
)
