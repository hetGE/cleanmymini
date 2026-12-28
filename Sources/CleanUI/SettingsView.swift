import SwiftUI
import AppKit
import CleanCore

/// The Settings window, laid out like System Settings: a sidebar (search field, then the panes)
/// and the open pane on the right. Every change goes through `SettingsRules.validated` and
/// `actions.updateSettings`; the view never writes `state.settings` itself.
@MainActor
public struct SettingsView: View {
    let state: AppState
    let actions: any AppActions
    let permissions: any PermissionActions
    let toolInfo: ToolInfo
    @Bindable var navigation: SettingsNavigation
    let appInfo: [String: Any]?
    let appIcon: NSImage?
    let preferences: UIPreferences

    /// The window's size. Every pane fits it without scrolling (checked by `SettingsLayoutTests`).
    /// 0.5 made it taller for the thirteen panes of the sidebar, 0.8 again for Updates (fourteen).
    public static let windowSize = CGSize(width: 760, height: 600)
    public static let sidebarWidth: CGFloat = 220

    public init(state: AppState, actions: any AppActions, permissions: any PermissionActions,
                toolInfo: ToolInfo? = nil, navigation: SettingsNavigation? = nil,
                appInfo: [String: Any]? = Bundle.main.infoDictionary, appIcon: NSImage? = nil,
                preferences: UIPreferences? = nil) {
        self.appInfo = appInfo
        self.appIcon = appIcon
        self.preferences = preferences ?? UIPreferences()
        self.state = state
        self.actions = actions
        self.permissions = permissions
        self.toolInfo = toolInfo ?? ToolInfo()
        self.navigation = navigation ?? SettingsNavigation()
    }

    /// Height of the title bar strip: the traffic lights and the pane title sit in it.
    static let titleBarHeight: CGFloat = 52

    public var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(state: state, navigation: navigation)
                .padding(.top, Self.titleBarHeight)
                .frame(width: Self.sidebarWidth)
                .frame(maxHeight: .infinity)
                .background(SidebarBackground())
            Divider()
            VStack(spacing: 0) {
                Text(navigation.pane.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .frame(height: Self.titleBarHeight)
                    .accessibilityAddTraits(.isHeader)
                SettingsDetail(state: state, actions: actions, permissions: permissions,
                               toolInfo: toolInfo, navigation: navigation, appInfo: appInfo, appIcon: appIcon,
                               preferences: preferences)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea()
        .environment(\.settingsHighlight, navigation.highlighted)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .background {
            // ⌘F focuses the sidebar search (invisible button that only carries the shortcut).
            Button("Search Settings") { navigation.focusSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// The translucent sidebar material of System Settings, running under the title bar.
struct SidebarBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The open pane.
struct SettingsDetail: View {
    let state: AppState
    let actions: any AppActions
    let permissions: any PermissionActions
    let toolInfo: ToolInfo
    let navigation: SettingsNavigation
    var appInfo: [String: Any]? = nil
    var appIcon: NSImage? = nil
    let preferences: UIPreferences
    var pollPermissions: Double? = 2
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch navigation.pane {
        case .general: GeneralPane(state: state, actions: actions, navigation: navigation, preferences: preferences, toolInfo: toolInfo)
        case .disk: DiskPane(state: state, actions: actions)
        case .automatic: AutomaticPane(state: state, actions: actions)
        case .cleaners: CleanersPane(state: state, actions: actions, toolInfo: toolInfo, navigation: navigation)
        case .developer: DeveloperToolsPane(state: state, actions: actions, toolInfo: toolInfo, navigation: navigation)
        case .custom: CustomCleanersPane(state: state, actions: actions, toolInfo: toolInfo, navigation: navigation)
        case .options: CleanerOptionsPane(state: state, actions: actions, navigation: navigation)
        case .appleAI: AppleAIPane(state: state, actions: actions, navigation: navigation)
        case .orbstack: OrbStackPane(state: state, actions: actions, navigation: navigation)
        case .mole: MolePane(state: state, actions: actions, toolInfo: toolInfo, navigation: navigation)
        case .permissions: PermissionsPane(state: state, actions: actions, permissions: permissions, pollSeconds: pollPermissions)
        case .history: HistoryPane(history: state.history, totals: state.totals)
        case .updates: UpdatesPane(state: state, actions: actions)
        case .about: AboutPane(info: appInfo, icon: appIcon ?? preferences.appIcon(appearanceIsDark: colorScheme == .dark),
                               totalsLine: Texts.totalsLine(state.totals))
        }
    }
}

// MARK: - Sidebar

struct SettingsSidebar: View {
    let state: AppState
    @Bindable var navigation: SettingsNavigation

    private var visible: (SettingID) -> Bool {
        { [state] id in SettingsVisibility.isVisible(id, state: state) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SidebarSearchField(text: $navigation.query,
                               prompt: "Search",
                               focusRequest: navigation.searchFocusRequest,
                               onMove: { navigation.moveSelection(by: $0, visible: visible) },
                               onReturn: { navigation.activateSelection(visible: visible) },
                               onCancel: { navigation.clearSearch() })
                .frame(height: 28)
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 6)
            if navigation.isSearching {
                results
            } else {
                paneList
            }
        }
    }

    private var paneList: some View {
        List(selection: Binding<SettingsPane?>(
            get: { navigation.pane },
            set: { if let pane = $0 { navigation.open(pane) } })) {
            ForEach(Array(SettingsPane.groups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(group) { pane in
                        PaneLabel(pane: pane).tag(pane)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityLabel("Settings sections")
    }

    @ViewBuilder
    private var results: some View {
        let results = navigation.results
        if results.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("No Results for “\(navigation.query.trimmingCharacters(in: .whitespaces))”")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: Binding<SettingID?>(
                get: { navigation.selectedResult },
                set: { if let id = $0 { navigation.choose(id, visible: visible) } })) {
                Section {
                    ForEach(results) { entry in
                        SearchResultLabel(entry: entry).tag(entry.id)
                    }
                } header: {
                    Text("\(results.count) result\(results.count == 1 ? "" : "s")")
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .accessibilityLabel("Search results")
        }
    }
}

/// Coloured rounded tile with a white symbol, like the icons in System Settings.
struct PaneIcon: View {
    let pane: SettingsPane
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(pane.tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: pane.symbol)
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

struct PaneLabel: View {
    let pane: SettingsPane
    var body: some View {
        HStack(spacing: 8) {
            PaneIcon(pane: pane)
            Text(pane.title)
        }
        .padding(.vertical, 1)
    }
}

struct SearchResultLabel: View {
    let entry: SettingEntry
    var body: some View {
        HStack(spacing: 8) {
            PaneIcon(pane: entry.pane)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).lineLimit(1)
                Text(entry.pane.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .help(entry.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title), in \(entry.pane.title)")
    }
}
