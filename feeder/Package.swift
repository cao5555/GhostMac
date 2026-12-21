// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacTouchFeeder",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "mac-touch-feeder", targets: ["MacTouchFeeder"]),
        .executable(name: "ghostmac-window", targets: ["GhostMacWindow"]),
        .executable(name: "GhostMac", targets: ["GhostMacApp"])
    ],
    targets: [
        .executableTarget(
            name: "MacTouchFeeder",
            path: "Sources/MacTouchFeeder",
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Network")
            ]
        ),
        .executableTarget(
            name: "GhostMacWindow",
            path: "Sources/GhostMacWindow",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .executableTarget(
            name: "GhostMacApp",
            path: "Sources/GhostMacApp",
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        )
    ]
)
