// swift-tools-version: 5.9
import PackageDescription

// 同一包同时承载可复用拼接库、两个离线诊断入口，以及随测试包复制的真实图片和回放帧夹具。
let package = Package(
    name: "StitcherKit",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "StitcherKit", targets: ["StitcherKit"]),
        .executable(name: "stitcher-replay", targets: ["StitcherReplay"]),
        .executable(name: "quality-eval", targets: ["QualityEval"]),
    ],
    targets: [
        .target(
            name: "StitcherKit",
            path: "Sources/StitcherKit"
        ),
        .executableTarget(
            name: "StitcherReplay",
            dependencies: ["StitcherKit"],
            path: "Sources/StitcherReplay"
        ),
        .executableTarget(
            name: "QualityEval",
            dependencies: ["StitcherKit"],
            path: "Sources/QualityEval"
        ),
        .testTarget(
            name: "StitcherKitTests",
            dependencies: ["StitcherKit"],
            path: "Tests/StitcherKitTests",
            resources: [
                .copy("TestImages"),
                .copy("TestFrames")
            ]
        ),
    ]
)
