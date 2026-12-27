import SwiftUI
import CleanCore

/// The app's only SwiftUI scene: an empty, never-inserted menu bar extra.
///
/// The visible interface is AppKit-owned: `MenuBarController` (status item + NSPopover with an
/// arrow) and `AppWindows` (Settings and log windows). This scene exists so the app keeps
/// the SwiftUI App lifecycle and its standard main menu (⌘Q through `applicationShouldTerminate`,
/// ⌘W, Edit commands in text fields) without opening any window at launch. The menu is shown
/// while one of the app's windows is in front; its About and Settings items open Settings.
public struct CleanMyMiniScene: Scene {
    let showAbout: @MainActor () -> Void
    let showSettings: @MainActor () -> Void

    public init(showAbout: @escaping @MainActor () -> Void = {},
                showSettings: @escaping @MainActor () -> Void = {}) {
        self.showAbout = showAbout
        self.showSettings = showSettings
    }

    public var body: some Scene {
        MenuBarExtra(isInserted: .constant(false)) {
            EmptyView()
        } label: {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(Texts.appName)") { showAbout() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
