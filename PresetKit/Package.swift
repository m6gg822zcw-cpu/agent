// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WujiePreset",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "WujiePreset", targets: ["WujiePreset"])
    ],
    targets: [
        .target(
            name: "WujiePreset",
            resources: [.copy("Engine.js")],
            linkerSettings: [.linkedFramework("JavaScriptCore")]
        ),
        .testTarget(name: "WujiePresetTests", dependencies: ["WujiePreset"])
    ]
)
