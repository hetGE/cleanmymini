import SwiftUI
import AppKit
import CleanCore
import CleanUI

@main
struct CleanMyMiniApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let env: AppEnvironment

    init() {
        Self.exitIfAlreadyRunning()
        env = AppEnvironment.shared
    }

    var body: some Scene {
        CleanMyMiniScene(state: env.state, actions: env.coordinator)
    }

    /// Single instance: another process with our bundle ID means we quit quietly.
    private static func exitIfAlreadyRunning() {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleID)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
        if !others.isEmpty {
            FileHandle.standardError.write(Data("CleanMyMini: already running (pid \(others[0].processIdentifier)); exiting.\n".utf8))
            exit(0)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironment.shared.launch()
        }
    }
}
