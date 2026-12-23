// swift-tools-version:5.4

import PackageDescription

let package = Package(
    name: "WiredBot",
    defaultLocalization: "en",
    platforms: [.macOS("13.0")],
    products: [
        .library(
            name: "WiredBotCore",
            targets: ["WiredBotCore"]
        ),
        .executable(
            name: "WiredBot",
            targets: ["WiredBotExecutable"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/nark/WiredSwift", .branch("main")),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "0.4.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")
    ],
    targets: [
        .target(
            name: "WiredBotCore",
            dependencies: [
                .product(name: "WiredSwift", package: "WiredSwift"),
                .product(name: "Crypto", package: "swift-crypto")
            ],
            path: "Sources/WiredBot"
        ),
        .testTarget(
            name: "WiredBotTests",
            dependencies: ["WiredBotCore"],
            path: "Tests/WiredBotTests"
        ),
        .executableTarget(
            name: "WiredBotExecutable",
            dependencies: [
                "WiredBotCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            path: "Sources/WiredBotExecutable"
        )
    ]
)

// The configuration app is made of AppKit and SwiftUI: elsewhere, the package is the bot alone.
#if os(macOS)
package.products.append(.executable(name: "WiredBotApp", targets: ["WiredBotApp"]))
package.targets.append(
    .executableTarget(
        name: "WiredBotApp",
        dependencies: ["WiredBotCore"],
        path: "Sources/WiredBotApp",
        resources: [
            .process("Resources")
        ]
    )
)
#endif
