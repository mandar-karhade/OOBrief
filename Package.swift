// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOBrief",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "OOBrief", targets: ["OOBrief"])
    ],
    dependencies: [
        .package(url: "https://github.com/soniqo/speech-swift", branch: "main")
    ],
    targets: [
        .executableTarget(
            name: "OOBrief",
            dependencies: [
                .product(name: "MossTranscribe", package: "speech-swift"),
                .product(name: "SupertonicTTS", package: "speech-swift"),
                .product(name: "AudioCommon", package: "speech-swift")
            ],
            path: "Sources/YapLite",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
