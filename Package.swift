// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClipKitPaste",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .library(name: "ClipKitCore", targets: ["ClipKitCore"]),
        .executable(name: "ClipKitPaste", targets: ["ClipKitPaste"])
    ],
    targets: [
        .target(
            name: "ClipKitCore",
            path: "Sources/ClipKitCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "ClipKitPaste",
            dependencies: ["ClipKitCore"],
            path: "Sources/ClipKitPaste"
        ),
        .testTarget(
            name: "ClipKitCoreTests",
            dependencies: ["ClipKitCore"],
            path: "Tests/ClipKitCoreTests"
        )
    ]
)
