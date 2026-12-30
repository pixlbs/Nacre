// swift-tools-version: 6.0
import PackageDescription

// Build with scripts/build-app.sh, which prepares both native libraries first.
let package = Package(
    name: "Nacre",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CNacre", path: "app/CNacre"),
        .binaryTarget(name: "GhosttyKit", path: "vendor/ghostty/macos/GhosttyKit.xcframework"),
        .executableTarget(
            name: "Nacre",
            dependencies: ["CNacre", "GhosttyKit"],
            path: "app/Nacre",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-Lzig-out/lib"]),
                .linkedLibrary("c++"),
                .linkedFramework("Carbon"),
            ]
        ),
    ]
)
