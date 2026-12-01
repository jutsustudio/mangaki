// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Mangaki",
    platforms: [.iOS(.v17), .macCatalyst(.v17)],
    products: [
        .library(name: "Mangaki", targets: ["Mangaki"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.0"),
        .package(url: "https://github.com/kean/Nuke.git", from: "13.2.3"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.20")
    ],
    targets: [
        .target(
            name: "Mangaki",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Nuke", package: "Nuke"),
                .product(name: "NukeUI", package: "Nuke"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ],
            path: "Sources/Mangaki",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "MangakiTests",
            dependencies: ["Mangaki"],
            path: "Tests/MangakiTests"
        )
    ]
)
