// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "swift-markdown-ui",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
        .iOS(.v17),
        .tvOS(.v17),
        .macCatalyst(.v17),
        .watchOS(.v10),
        .visionOS(.v2)
    ],
    products: [
        .library(
            name: "MarkdownUI",
            targets: ["MarkdownUI"]
        ),
        .library(
            name: "MarkdownUIEditor",
            targets: ["MarkdownUIEditor"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-docc-plugin", exact: "1.5.0"),
        .package(url: "https://github.com/modern-swift-dev/swift-snapshot-testing", "3.1.0" ..< "5.0.0"),
        .package(url: "https://github.com/swiftlang/swift-cmark", from: "0.8.0")
    ],
    targets: [
        // Code both libraries share. It isn't a product, so it adds nothing to their public interfaces.
        .target(
            name: "MarkdownUICore",
            dependencies: [
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ],
            resources: [.process("Resources")]
        ),
        .target(
            name: "MarkdownUI",
            dependencies: [
                "MarkdownUICore",
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ]
        ),
        .target(
            name: "MarkdownUIEditor",
            dependencies: [
                "MarkdownUICore",
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ]
        ),
        .testTarget(
            name: "MarkdownUITests",
            dependencies: [
                "MarkdownUI",
                "MarkdownUICore",
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing")
            ],
            exclude: ["__Snapshots__"],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "MarkdownUIEditorTests",
            dependencies: [
                "MarkdownUIEditor",
                "MarkdownUICore",
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing")
            ],
            exclude: ["Snapshots/__Snapshots__"]
        )
    ],
    swiftLanguageModes: [.v6]
)
