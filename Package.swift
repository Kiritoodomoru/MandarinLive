// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MandarinLive",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "MandarinLive", targets: ["MandarinLive"])
    ],
    targets: [
        .executableTarget(
            name: "MandarinLive",
            path: "Sources/MandarinLive",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("Translation"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
