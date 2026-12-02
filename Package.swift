// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DockBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "DockBar",
            path: "Sources/DockBar"
        )
    ]
)
