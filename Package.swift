// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ViPi",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "ViPi", targets: ["ViPi"])],
    targets: [
        .binaryTarget(name: "ViPiCoreRust", path: "Sources/ViPiCore.xcframework"),
        .target(name: "ViPiCore", dependencies: ["ViPiCoreRust"]),
        .executableTarget(
            name: "ViPi",
            dependencies: ["ViPiCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
