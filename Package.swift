// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WattBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "WattBar", targets: ["WattBar"])
    ],
    targets: [
        .target(
            name: "WattBarCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "WattBar",
            dependencies: ["WattBarCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "WattBarCoreTests",
            dependencies: ["WattBarCore"]
        )
    ]
)
