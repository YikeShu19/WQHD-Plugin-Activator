// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WQHDPluginActivator",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "WQHDCore", targets: ["WQHDCore"]),
        .executable(name: "wqhd-inspect", targets: ["WQHDInspect"])
    ],
    targets: [
        .target(name: "WQHDCore"),
        .executableTarget(name: "WQHDInspect", dependencies: ["WQHDCore"]),
        .testTarget(name: "WQHDCoreTests", dependencies: ["WQHDCore"])
    ]
)
