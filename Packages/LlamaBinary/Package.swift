// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "LlamaBinary",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "LlamaBinary", targets: ["llama"])
    ],
    targets: [
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13559/llama-b13559-xcframework.zip",
            checksum: "fe262ea74a7f77ff3457c9f95ac3f32adddedc377dd269048beddbf628556890"
        )
    ]
)
