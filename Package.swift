// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpeakEasy",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SpeakEasy", targets: ["SpeakEasy"])
    ],
    targets: [
        .executableTarget(
            name: "SpeakEasy",
            path: "Sources/SpeakEasy",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("EventKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("Network"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
