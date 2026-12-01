// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YapLite",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "YapLite", targets: ["YapLite"])
    ],
    dependencies: [
        .package(url: "https://github.com/soniqo/speech-swift", branch: "main")
    ],
    targets: [
        .executableTarget(
            name: "YapLite",
            dependencies: [
                .product(name: "MossTranscribe", package: "speech-swift"),
                .product(name: "AudioCommon", package: "speech-swift")
            ],
            path: "Sources/YapLite",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
