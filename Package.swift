// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TouchBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "TouchBar",
            path: "Sources/TouchBar"
        )
    ]
)
