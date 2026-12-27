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
        // The status item, popover and windows are AppKit-owned (MenuBarController, created in
        // AppEnvironment.launch); this scene only keeps the SwiftUI lifecycle and main menu.
        CleanMyMiniScene(showAbout: { AppEnvironment.shared.showAbout() },
                         showSettings: { AppEnvironment.shared.showSettings() })
    }

    /// Single instance: another process with our bundle ID means we quit quietly.
    /// A `--dry-run` instance is exempt: it cleans and changes nothing, so it can be looked at
    /// next to a real copy that is already running.
    private static func exitIfAlreadyRunning() {
        if CommandLine.arguments.contains("--dry-run") { return }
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

    /// Quit is refused while a clean is running, whichever way it was asked for (popover button,
    /// ⌘Q in the Settings or Permissions window, the app menu). Logout, restart and shutdown are
    /// let through: they carry a quit reason, a plain Quit does not.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard case .cleaning = AppEnvironment.shared.state.phase else { return .terminateNow }
            let reason = NSAppleEventManager.shared().currentAppleEvent?
                .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
            return reason != nil ? .terminateNow : .terminateCancel
        }
    }
}
