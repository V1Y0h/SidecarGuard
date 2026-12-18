// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SidecarGuard",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "SidecarGuard", targets: ["SidecarGuard"])
    ],
    targets: [
        .executableTarget(
            name: "SidecarGuard",
            path: "Sources/SidecarGuard"
        )
    ]
)
