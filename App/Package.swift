// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "Facet",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "FacetCore", targets: ["FacetCore"]),
        .executable(name: "facet", targets: ["FacetCLI"]),
        .executable(name: "FacetApp", targets: ["FacetApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.3.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0-rc.2"),
        .package(url: "https://github.com/bitbemol/swift-fsrs.git", revision: "cfcec4ea380c77c44f654743cc979bcd6b24ed83"),
    ],
    targets: [
        .target(name: "FacetCore", dependencies: [
            .product(name: "GRDB", package: "GRDB.swift"), "Yams",
            .product(name: "FSRS", package: "swift-fsrs"),
        ]),
        .executableTarget(name: "FacetCLI", dependencies: [
            "FacetCore", .product(name: "MCP", package: "swift-sdk"),
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
        .target(name: "FloCore", path: "Vendor/flo-state/Sources/FloCore",
                resources: [.copy("Resources")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "FloKit", dependencies: ["FloCore"], path: "Vendor/flo-state/Sources/FloKit",
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "FacetApp", dependencies: ["FacetCore", "FloCore", "FloKit"]),
        .target(name: "FacetFixtures", path: "Tests/FacetFixtures",
                resources: [.copy("Fixtures"), .copy("fake-agent")]),
        .testTarget(name: "FacetCoreTests", dependencies: [
            "FacetCore", "FloCore", "FacetFixtures", .product(name: "FSRS", package: "swift-fsrs"),
        ]),
        .testTarget(name: "FacetAppTests", dependencies: ["FacetApp", "FacetCore", "FloKit", "FacetFixtures"]),
        .testTarget(name: "FacetCLITests", dependencies: [
            "FacetCLI", "FacetFixtures", .product(name: "MCP", package: "swift-sdk"),
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
    ]
)
