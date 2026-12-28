// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Swift-Content-Engine",
    // Same floors as Swift-Content-Collections and Swift-SQLite.
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "ContentEngine", targets: ["ContentEngine"]),
        .library(name: "ContentEngineGit", targets: ["ContentEngineGit"]),
        .library(name: "ContentEngineSQLite", targets: ["ContentEngineSQLite"]),
        .library(name: "ContentEngineXLSX", targets: ["ContentEngineXLSX"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ThorFuchs/Swift-Content-Collections.git", from: "1.1.1", traits: []),
        // Content Collections decides the Swift-JSON version.
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "2.0.0"),
        // Without the trait `SwiftJSON`, which this package does not need.
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", from: "1.8.0"),
        // Both are below 1.0, so their types stay out of the public API.
        .package(url: "https://github.com/ThorFuchs/Swift-XLSX.git", from: "0.1.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-Git.git", from: "0.2.0"),
    ],
    targets: [
        .target(name: "ContentEngine", dependencies: [
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
        ]),
        .target(name: "ContentEngineGit", dependencies: [
            "ContentEngine",
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
            .product(name: "Git", package: "Swift-Git"),
        ]),
        .target(name: "ContentEngineSQLite", dependencies: [
            "ContentEngine",
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
            .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "SQLiteSwift", package: "Swift-SQLite"),
            .product(name: "SQLiteSwiftModels", package: "Swift-SQLite"),
        ]),
        .target(name: "ContentEngineXLSX", dependencies: [
            "ContentEngine",
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
            .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "XLSX", package: "Swift-XLSX"),
        ]),
        .testTarget(name: "ContentEngineTests", dependencies: [
            "ContentEngine",
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
        ]),
        .testTarget(name: "ContentEngineGitTests", dependencies: [
            "ContentEngine", "ContentEngineGit",
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
        ]),
        .testTarget(name: "ContentEngineSQLiteTests", dependencies: [
            "ContentEngine", "ContentEngineSQLite",
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
            .product(name: "ContentCollectionsMarkdown", package: "Swift-Content-Collections"),
            .product(name: "ContentCollectionsYAML", package: "Swift-Content-Collections"),
            .product(name: "SQLiteSwift", package: "Swift-SQLite"),
            .product(name: "SQLiteSwiftModels", package: "Swift-SQLite"),
        ]),
        .testTarget(name: "ContentEngineXLSXTests", dependencies: [
            "ContentEngine", "ContentEngineXLSX",
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
        ], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
