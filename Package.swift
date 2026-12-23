// Swift package manifest for the P2.1c import core and ByteView parser.
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WQHDImportCorePrototype",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "WQHDImportCore", targets: ["WQHDImportCore"])
    ],
    targets: [
        .target(name: "WQHDImportCore", dependencies: ["WQHDCoreByteViewPrototype"]),
        .testTarget(name: "WQHDImportCoreTests", dependencies: ["WQHDImportCore"]),
        .target(name: "WQHDCoreByteViewPrototype"),
        .testTarget(name: "WQHDCoreByteViewPrototypeTests", dependencies: ["WQHDCoreByteViewPrototype"])
    ]
)
