// swift-tools-version:5.9
// whisper.cpp (MIT) as a prebuilt XCFramework from its GitHub releases: on-device
// speech recognition used to time lyrics that come without timings.
import PackageDescription

let package = Package(
    name: "WhisperBinary",
    platforms: [.tvOS(.v17), .iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "WhisperBinary", targets: ["whisper"])
    ],
    targets: [
        .binaryTarget(
            name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
            checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
        )
    ]
)
