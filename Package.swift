// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Melograph",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Melograph", targets: ["Melograph"]),
    ],
    targets: [
        .executableTarget(
            name: "Melograph",
            path: "Sources/Melograph",
            resources: [
                .copy("Web"),
                .copy("Sample"),
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("WebKit"),
            ]
        ),
    ]
)
