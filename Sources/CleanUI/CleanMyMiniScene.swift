import SwiftUI
import AppKit
import CleanCore

/// The whole interface: menu bar item + popover, and the settings/history window.
/// The app target creates the state and actions and uses this as its `body`.
public struct CleanMyMiniScene: Scene {
    public static let settingsWindowID = "settings"

    let state: AppState
    let actions: any AppActions

    public init(state: AppState, actions: any AppActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some Scene {
        MenuBarExtra {
            PopoverHost(state: state, actions: actions)
        } label: {
            MenuBarLabel(state: state)
        }
        .menuBarExtraStyle(.window)

        Window("CleanMyMini Settings", id: Self.settingsWindowID) {
            SettingsView(state: state, actions: actions)
        }
        .windowResizability(.contentSize)
    }
}

/// Wraps the popover so its Settings button can open the window and bring the
/// (LSUIElement) app to the front.
struct PopoverHost: View {
    let state: AppState
    let actions: any AppActions
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        PopoverView(state: state, actions: actions) {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: CleanMyMiniScene.settingsWindowID)
        }
        .onAppear { actions.refreshEstimates() }
    }
}
