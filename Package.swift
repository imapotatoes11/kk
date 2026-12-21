// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "kk",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "kk", targets: ["kk"])
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", from: "3.0.1"),
        .package(url: "https://github.com/LiYanan2004/MarkdownView.git", from: "3.0.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.10.1"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0", traits: []),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
        .package(path: "Packages/LlamaBinary")
    ],
    targets: [
        .executableTarget(
            name: "kk",
            dependencies: [
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "MarkdownView", package: "MarkdownView"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "LlamaBinary", package: "LlamaBinary")
            ],
            path: "Sources/kk",
            exclude: ["Resources/Info.plist", "Resources/AppIcon.icon"],
            resources: [.copy("Resources/Mermaid"), .copy("Resources/AppIconLight.png"), .copy("Resources/AppIconDark.png"), .copy("Resources/AppIconDark.icns")]
        ),
        .testTarget(
            name: "kkTests",
            dependencies: ["kk"],
            path: "Tests/kkTests"
        )
    ]
)
