// Swift package manifest for the P2.1c import core, ByteView parser and P3.1 capability model.
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WQHDImportCorePrototype",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "WQHDImportCore", targets: ["WQHDImportCore"]),
        .library(name: "WQHDCapabilityCore", targets: ["WQHDCapabilityCore"]),
        .library(name: "WQHDImportCapabilityBridge", targets: ["WQHDImportCapabilityBridge"]),
        .executable(name: "WQHDLockProbe", targets: ["WQHDLockProbe"])
    ],
    targets: [
        .target(name: "WQHDImportCore", dependencies: ["WQHDCoreByteViewPrototype"]),
        .target(name: "WQHDCapabilityCore"),
        .target(name: "WQHDImportCapabilityBridge", dependencies: ["WQHDImportCore", "WQHDCoreByteViewPrototype", "WQHDCapabilityCore"]),
        .executableTarget(name: "WQHDLockProbe"),
        .testTarget(name: "WQHDImportCoreTests", dependencies: ["WQHDImportCore"]),
        .testTarget(name: "WQHDCapabilityCoreTests", dependencies: ["WQHDCapabilityCore"]),
        .testTarget(name: "WQHDImportCapabilityBridgeTests", dependencies: ["WQHDImportCapabilityBridge", "WQHDImportCore", "WQHDCoreByteViewPrototype", "WQHDCapabilityCore"]),
        .target(name: "WQHDCoreByteViewPrototype"),
        .testTarget(name: "WQHDCoreByteViewPrototypeTests", dependencies: ["WQHDCoreByteViewPrototype"])
    ]
)
