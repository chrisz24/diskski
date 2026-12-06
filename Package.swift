// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "Diskski",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Diskski", targets: ["Diskski"]),
        .library(name: "DiskskiKit", targets: ["DiskskiKit"]),
    ],
    targets: [
        .executableTarget(
            name: "Diskski",
            dependencies: ["DiskskiKit"],
            path: "Sources/Diskski"
        ),
        // Scanner, safety rules, cleaner and size accounting. No UI and no AppKit, so it's fully testable.
        .target(
            name: "DiskskiKit",
            path: "Sources/DiskskiKit"
        ),
        .testTarget(
            name: "DiskskiKitTests",
            dependencies: ["DiskskiKit"],
            path: "Tests/DiskskiKitTests"
        ),
    ]
)
