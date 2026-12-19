// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DTools",
    platforms: [.macOS("14.2")],
    targets: [
        // Shared FlexDrop client (used by the app and the Share extension)
        .target(name: "FlexDropKit", path: "Sources/FlexDropKit"),

        .executableTarget(
            name: "DTools",
            dependencies: ["FlexDropKit"],
            path: "Sources/DTools",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("ServiceManagement")
            ]
        ),

        // "FlexDrop" in the macOS Share menu (packaged as D-Tools.app/Contents/PlugIns/FlexDropShare.appex)
        .executableTarget(
            name: "FlexDropShare",
            dependencies: ["FlexDropKit"],
            path: "Sources/FlexDropShare",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain", "-Xlinker", "-application_extension"])]
        )
    ]
)
