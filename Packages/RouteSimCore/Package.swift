// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RouteSimCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "RouteSimCore", targets: ["RouteSimCore"]),
    ],
    targets: [
        .target(name: "RouteSimCore"),
        .testTarget(
            name: "RouteSimCoreTests",
            dependencies: ["RouteSimCore"]
        ),
    ]
)
