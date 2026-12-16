// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Uranus",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Uranus", targets: ["Uranus"])
    ],
    targets: [
        .executableTarget(
            name: "Uranus",
            path: "Sources/Uranus",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Network")
            ]
        )
    ]
)
