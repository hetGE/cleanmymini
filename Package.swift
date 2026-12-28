// swift-tools-version: 6.0
import PackageDescription

// Build with Xcode's toolchain:
//   export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "CleanMyMini",
    platforms: [.macOS(.v14)],
    targets: [
        // Shared contracts. Frozen: change only through the orchestrator.
        .target(name: "CleanCore", swiftSettings: v5),
        // XPC interface shared by the app and the root daemon.
        .target(name: "CleanRootProtocol", swiftSettings: v5),
        // Disk monitor, activity probe, coordinator, settings and history stores.
        .target(name: "CleanEngine", dependencies: ["CleanCore"], swiftSettings: v5),
        // Runs the embedded scripts; talks to the root daemon.
        .target(name: "CleanRunner", dependencies: ["CleanCore", "CleanRootProtocol"], swiftSettings: v5),
        // SwiftUI menu bar label, popover, settings, notifications.
        .target(name: "CleanUI", dependencies: ["CleanCore"], swiftSettings: v5),
        // Root launch daemon.
        .executableTarget(name: "CleanMyMiniDaemon", dependencies: ["CleanRootProtocol"], swiftSettings: v5),
        // The menu bar app.
        .executableTarget(name: "CleanMyMini", dependencies: ["CleanCore", "CleanEngine", "CleanRunner", "CleanRootProtocol", "CleanUI"], swiftSettings: v5),
        .testTarget(name: "CleanEngineTests", dependencies: ["CleanEngine"], swiftSettings: v5),
        .testTarget(name: "CleanRunnerTests", dependencies: ["CleanRunner"], swiftSettings: v5),
        .testTarget(name: "CleanUITests", dependencies: ["CleanUI"], swiftSettings: v5),
    ]
)
