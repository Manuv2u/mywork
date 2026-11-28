// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MyWork",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MyWork",
            path: "Sources/MyWork",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
