// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacSweeper",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "MacSweeper",
            path: "Sources"
        ),
        .testTarget(
            name: "MacSweeperTests",
            dependencies: ["MacSweeper"],
            path: "Tests/MacSweeperTests"
        )
    ]
)
