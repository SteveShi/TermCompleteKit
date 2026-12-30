// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TermCompleteKit",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "TermCompleteKit",
            targets: ["TermCompleteKit"]
        ),
        .library(
            name: "TermCompleteKitCore",
            targets: ["TermCompleteKitCore"]
        ),
        .library(
            name: "TermCompleteKitUI",
            targets: ["TermCompleteKitUI"]
        )
    ],
    targets: [
        .target(
            name: "TermCompleteKitCore",
            resources: [
                .copy("Resources/completions.sqlite.gz")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .target(
            name: "TermCompleteKitUI",
            dependencies: [
                "TermCompleteKitCore"
            ]
        ),
        .target(
            name: "TermCompleteKit",
            dependencies: [
                "TermCompleteKitCore",
                "TermCompleteKitUI"
            ]
        ),
        .testTarget(
            name: "TermCompleteKitTests",
            dependencies: [
                "TermCompleteKit",
                "TermCompleteKitCore",
                "TermCompleteKitUI"
            ]
        )
    ]
)
