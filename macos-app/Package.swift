// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PS5TrophySync",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "PS5TrophyCore",
            targets: ["PS5TrophyCore"]
        ),
        .executable(
            name: "PS5TrophySyncApp",
            targets: ["PS5TrophySyncApp"]
        )
    ],
    targets: [
        .target(
            name: "PS5TrophyCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "PS5TrophySyncApp",
            dependencies: ["PS5TrophyCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "PS5TrophyCoreTests",
            dependencies: ["PS5TrophyCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
