// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InternalDisplayOff",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "InternalDisplayOffCore",
            targets: ["InternalDisplayOffCore"]
        )
    ],
    targets: [
        .target(
            name: "InternalDisplayOffCore",
            path: "Sources",
            exclude: [
                "App/InternalDisplayOffApp.swift"
            ],
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "InternalDisplayOffTests",
            dependencies: ["InternalDisplayOffCore"],
            path: "Tests/InternalDisplayOffTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
