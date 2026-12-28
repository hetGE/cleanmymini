import SwiftUI
import AppKit
import CleanCore

/// The app's only SwiftUI scene: an empty, never-inserted menu bar extra.
///
/// The visible interface is AppKit-owned: `MenuBarController` (status item + NSPopover with an
/// arrow) and `AppWindows` (Settings and log windows). This scene exists so the app keeps
/// the SwiftUI App lifecycle and its standard main menu (⌘Q through `applicationShouldTerminate`,
/// ⌘W, Edit commands in text fields) without opening any window at launch. The menu is shown
/// while one of the app's windows is in front (and whenever the app is active with its Dock icon
/// shown); its About and Settings items open Settings. Toggle Sidebar, the toolbar items and the
/// help book SwiftUI adds are left out; `MainMenuTidy` then drops the View menu left empty.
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
            // The windows are AppKit's, so SwiftUI adds no Close item of its own: ⌘W comes from here.
            CommandGroup(replacing: .saveItem) {
                Button("Close") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("w", modifiers: .command)
            }
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(replacing: .toolbar) {}
            CommandGroup(replacing: .help) {}
        }
    }
}

/// Removes the View menu while it holds nothing but separators (SwiftUI keeps it, and puts it back
/// when the menu is rebuilt, e.g. when the Dock icon appears, even with every item replaced away).
@MainActor
public enum MainMenuTidy {
    @discardableResult
    public static func prune(_ menu: NSMenu?) -> [String] {
        guard let menu else { return [] }
        var removed: [String] = []
        for item in menu.items.dropFirst() where item.title == "View" {      // never the app menu
            guard let sub = item.submenu, sub.items.allSatisfy(\.isSeparatorItem) else { continue }
            removed.append(item.title)
            menu.removeItem(item)
        }
        // The menu bar keeps drawing a removed menu until the main menu is set again.
        if !removed.isEmpty, menu === NSApp.mainMenu {
            NSApp.mainMenu = nil
            NSApp.mainMenu = menu
        }
        return removed
    }

    /// Prunes now, and again whenever an item is added to the main menu or the app becomes active.
    public static func start() {
        DispatchQueue.main.async { prune(NSApp.mainMenu) }
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, menu === NSApp.mainMenu || menu.supermenu === NSApp.mainMenu else { return }
                DispatchQueue.main.async { prune(NSApp.mainMenu) }
            }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { _ = prune(NSApp.mainMenu) }
        }
    }
}
