// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Commit",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "Swift-Content-Engine", path: "../..")],
    targets: [
        .executableTarget(name: "Commit", dependencies: [
            .product(name: "ContentEngine", package: "Swift-Content-Engine"),
            .product(name: "ContentEngineGit", package: "Swift-Content-Engine"),
        ]),
    ]
)
