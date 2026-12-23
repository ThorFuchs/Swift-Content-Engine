// swift-tools-version: 6.4
import PackageDescription

// An outside client that uses the product ContentEngine alone. Scripts/check-files-only.sh checks that it links no SQLite.
let package = Package(
    name: "FilesOnly",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "Swift-Content-Engine", path: "../..")],
    targets: [
        .executableTarget(name: "FilesOnly", dependencies: [.product(name: "ContentEngine", package: "Swift-Content-Engine")]),
    ]
)
