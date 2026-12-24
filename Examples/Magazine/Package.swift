// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Magazine",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "Swift-Content-Engine", path: "../.."),
        .package(url: "https://github.com/ThorFuchs/Swift-Content-Collections.git", from: "1.1.1", traits: []),
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", from: "1.8.0"),
    ],
    targets: [
        .executableTarget(name: "Magazine", dependencies: [
            .product(name: "ContentEngine", package: "Swift-Content-Engine"),
            .product(name: "ContentEngineSQLite", package: "Swift-Content-Engine"),
            .product(name: "ContentCollections", package: "Swift-Content-Collections"),
            .product(name: "ContentCollectionsMarkdown", package: "Swift-Content-Collections"),
            .product(name: "ContentCollectionsYAML", package: "Swift-Content-Collections"),
            .product(name: "SQLiteSwift", package: "Swift-SQLite"),
        ]),
    ]
)
