// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PadTab",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PadTab",
            path: "Sources/PadTab",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
