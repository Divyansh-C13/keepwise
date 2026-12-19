// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Keepwise",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "KeepwiseCore", targets: ["KeepwiseCore"]),
        .executable(name: "keepwise", targets: ["keepwise"]),
        .executable(name: "KeepwiseApp", targets: ["KeepwiseApp"]),
        .executable(name: "keepwise-mcp", targets: ["keepwise-mcp"]),
    ],
    targets: [
        .target(
            name: "KeepwiseCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(name: "KeepwiseTests", dependencies: ["KeepwiseCore"], path: "Tests/KeepwiseTests"),
        .executableTarget(name: "keepwise", dependencies: ["KeepwiseCore"]),
        .executableTarget(name: "KeepwiseApp", dependencies: ["KeepwiseCore"],
                         linkerSettings: [.linkedFramework("AVKit"), .linkedFramework("MapKit"), .linkedFramework("Charts")]),
        .executableTarget(name: "keepwise-mcp", dependencies: ["KeepwiseCore"]),
    ],
    swiftLanguageModes: [.v5]
)
