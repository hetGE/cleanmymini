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
        // The control channel's protocol and socket (app <-> `cleanmymini` command); no app code.
        .target(name: "CleanControl", swiftSettings: v5),
        // Disk monitor, activity probe, coordinator, settings and history stores, control service.
        .target(name: "CleanEngine", dependencies: ["CleanCore", "CleanControl"], swiftSettings: v5),
        // System leftovers (1.1): the stale-item rules, shared by the app and the root daemon.
        // Foundation and Darwin only; the tests run every rule as the user against fixtures.
        .target(name: "CleanSweep", swiftSettings: v5),
        // Runs the embedded scripts; talks to the root daemon.
        .target(name: "CleanRunner", dependencies: ["CleanCore", "CleanRootProtocol", "CleanSweep"], swiftSettings: v5),
        // Updates (0.8): release feed, download, checks, swap and relaunch. Foundation and Security only.
        .target(name: "CleanUpdate", swiftSettings: v5),
        // SwiftUI menu bar label, popover, settings, notifications.
        .target(name: "CleanUI", dependencies: ["CleanCore"], swiftSettings: v5),
        // Root launch daemon.
        .executableTarget(name: "CleanMyMiniDaemon", dependencies: ["CleanRootProtocol", "CleanSweep"], swiftSettings: v5),
        // The menu bar app.
        .executableTarget(name: "CleanMyMini", dependencies: ["CleanCore", "CleanControl", "CleanEngine", "CleanRunner", "CleanRootProtocol", "CleanSweep", "CleanUI", "CleanUpdate"], swiftSettings: v5),
        // The `cleanmymini` command (Contents/Helpers/cleanmymini in the app): a thin client.
        .executableTarget(name: "CleanMyMiniCLI", dependencies: ["CleanCore", "CleanControl", "CleanEngine"], swiftSettings: v5),
        .testTarget(name: "CleanControlTests", dependencies: ["CleanControl"], swiftSettings: v5),
        .testTarget(name: "CleanEngineTests", dependencies: ["CleanEngine", "CleanControl"], swiftSettings: v5),
        .testTarget(name: "CleanRunnerTests", dependencies: ["CleanRunner", "CleanSweep"], swiftSettings: v5),
        .testTarget(name: "CleanSweepTests", dependencies: ["CleanSweep"], swiftSettings: v5),
        .testTarget(name: "CleanUpdateTests", dependencies: ["CleanUpdate"], swiftSettings: v5),
        .testTarget(name: "CleanUITests", dependencies: ["CleanUI"], swiftSettings: v5),
    ]
)
