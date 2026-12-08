// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VoiceInput",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.18.0"),
        // Intel 构建机的 Swift 6.1 无法解析 1.3+（要求 Swift 6.2+），显式锁定兼容版本
        .package(url: "https://github.com/apple/swift-collections.git", exact: "1.2.1")
    ],
    targets: [
        .target(
            name: "CVozPunct",
            path: "CVozPunct",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("onnxruntime"),
                .unsafeFlags(["-L", "Vendor/onnxruntime/lib"])
            ]
        ),
        .executableTarget(
            name: "VoiceInput",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
                "CVozPunct"
            ],
            path: "Sources"
        )
    ]
)
