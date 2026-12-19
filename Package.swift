// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MyTranslation",
    defaultLocalization: "es",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "MyTranslationCore",
            targets: ["MyTranslationCore"]
        ),
        .executable(
            name: "MyTranslation",
            targets: ["MyTranslation"]
        )
    ],
    targets: [
        .target(
            name: "MyTranslationCore",
            path: "Sources/MyTranslationCore",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech"),
                .linkedFramework("Translation"),
                .linkedFramework("Security"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "MyTranslation",
            dependencies: ["MyTranslationCore"],
            path: "Sources/MyTranslation",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Translation"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation")
            ]
        ),
        .testTarget(
            name: "MyTranslationTests",
            dependencies: ["MyTranslationCore"],
            path: "Tests/MyTranslationTests"
        )
    ]
)
