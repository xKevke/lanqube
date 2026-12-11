// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Lanqube",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CNetHelpers", path: "Sources/CNetHelpers"),
        .executableTarget(
            name: "Lanqube",
            dependencies: ["CNetHelpers"],
            path: "Sources/Lanqube",
            exclude: ["Resources"]
        ),
    ]
)
