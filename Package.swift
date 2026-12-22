// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Utter",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "UtterApp", targets: ["UtterApp"]),
        .executable(name: "utter", targets: ["utter"]),
        .library(name: "UtterCore", targets: ["UtterCore"]),
    ],
    targets: [
        .target(
            name: "UtterCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "UtterApp",
            dependencies: ["UtterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "utter",
            dependencies: ["UtterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "UtterCoreTests",
            dependencies: ["UtterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
