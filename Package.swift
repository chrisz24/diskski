// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "Diskski",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Diskski", targets: ["Diskski"]),
        .library(name: "DiskskiKit", targets: ["DiskskiKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "Diskski",
            dependencies: ["DiskskiKit", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Diskski",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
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
