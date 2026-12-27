import SwiftUI
import AppKit
import CleanCore

/// The whole interface: menu bar item + popover, the settings/history window and the permissions window.
/// The app target creates the state and actions and uses this as its `body`.
public struct CleanMyMiniScene: Scene {
    public static let settingsWindowID = "settings"
    public static let permissionsWindowID = "permissions"

    let state: AppState
    let actions: any AppActions
    let permissions: any PermissionActions
    let quit: () -> Void

    public init(state: AppState, actions: any AppActions, permissions: any PermissionActions, quit: @escaping () -> Void) {
        self.state = state
        self.actions = actions
        self.permissions = permissions
        self.quit = quit
    }

    public var body: some Scene {
        MenuBarExtra {
            PopoverHost(state: state, actions: actions, permissions: permissions, quit: quit)
        } label: {
            MenuBarLabel(state: state)
        }
        .menuBarExtraStyle(.window)

        Window("CleanMyMini Settings", id: Self.settingsWindowID) {
            SettingsView(state: state, actions: actions)
        }
        .windowResizability(.contentSize)

        Window("Permissions", id: Self.permissionsWindowID) {
            PermissionsView(state: state, actions: permissions)
        }
        .windowResizability(.contentSize)
    }
}

/// Wraps the popover so its buttons can open the windows and bring the (LSUIElement) app to the front.
struct PopoverHost: View {
    let state: AppState
    let actions: any AppActions
    let permissions: any PermissionActions
    let quit: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        PopoverView(state: state, actions: actions,
                    openSettings: { open(CleanMyMiniScene.settingsWindowID) },
                    openPermissions: { open(CleanMyMiniScene.permissionsWindowID) },
                    quit: quit)
            .onAppear {
                actions.refreshEstimates()
                permissions.refreshPermissions()
            }
    }

    private func open(_ id: String) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }
}
