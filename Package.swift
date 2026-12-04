// swift-tools-version:6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

var dependencies: [Package.Dependency] = []

var targets: [Target] = [
    .target(
        name: "KaikuCore",
        swiftSettings: swift5
    ),
    .executableTarget(
        name: "kaiku-mcp",
        dependencies: ["KaikuCore"],
        swiftSettings: swift5
    ),
    .testTarget(
        name: "KaikuCoreTests",
        dependencies: ["KaikuCore"],
        swiftSettings: swift5
    ),
]

#if !os(Windows)
dependencies += [
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    .package(url: "https://github.com/gabry-ts/partiti-ui", from: "0.3.0"),
]

targets += [
    .executableTarget(
        name: "Kaiku",
        dependencies: [
            "KaikuCore",
            .product(name: "Sparkle", package: "Sparkle"),
            .product(name: "PartitiUI", package: "partiti-ui"),
        ],
        swiftSettings: swift5
    ),
]
#endif

let package = Package(
    name: "Kaiku",
    platforms: [.macOS("14.2"), .iOS("26.0")],
    products: [
        .library(name: "KaikuCore", targets: ["KaikuCore"]),
    ],
    dependencies: dependencies,
    targets: targets
)
