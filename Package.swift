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
            name: "CSMC"
        ),
        .target(
            name: "WattBarCore",
            dependencies: ["CSMC"],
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
