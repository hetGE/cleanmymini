import SwiftUI
import CleanCore

/// The app's only SwiftUI scene: an empty, never-inserted menu bar extra.
///
/// The visible interface is AppKit-owned: `MenuBarController` (status item + NSPopover with an
/// arrow) and `AppWindows` (Settings and Permissions windows). This scene exists so the app keeps
/// the SwiftUI App lifecycle and its standard main menu (⌘Q through `applicationShouldTerminate`,
/// ⌘W, Edit commands in text fields) without opening any window at launch.
public struct CleanMyMiniScene: Scene {
    public init() {}

    public var body: some Scene {
        MenuBarExtra(isInserted: .constant(false)) {
            EmptyView()
        } label: {
            EmptyView()
        }
    }
}
