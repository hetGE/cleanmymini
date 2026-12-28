import SwiftUI
import Observation
import CleanCore

/// Where the Settings window is: the open pane, the sidebar search, and the row briefly
/// highlighted after a search result was chosen. Owned by `AppWindows`, so the menu bar,
/// the About menu item and the popover can open a given pane while the window is open.
@MainActor @Observable
public final class SettingsNavigation {
    public var pane: SettingsPane
    /// Text of the sidebar search field.
    public var query: String = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    /// The search result the sidebar shows selected (arrow keys move it).
    public var selectedResult: SettingID?
    /// The row drawn highlighted right now; cleared by itself.
    public private(set) var highlighted: SettingID?
    /// Bumped to ask the sidebar search field for keyboard focus (⌘F).
    public private(set) var searchFocusRequest = 0
    /// A cleaner whose script the Cleaners pane should show (the viewer opens and clears it).
    public var scriptRequest: CleanerID?
    /// Set to open General's "Install…" sheet of the command line tool (`--show-cli-install`).
    public var commandLineToolRequest = false
    /// Opens the editor of this custom cleaner in Settings › Your Cleaners ("new" for a new one).
    public var customEditRequest: String?
    /// How long a revealed row stays highlighted.
    public var highlightSeconds: Double = 1.6

    private var highlightToken = 0

    public init(pane: SettingsPane = .general) { self.pane = pane }

    public var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    public var results: [SettingEntry] { SettingsCatalog.search(query) }

    /// Opens a pane from the sidebar or from elsewhere in the app.
    public func open(_ pane: SettingsPane) {
        self.pane = pane
    }

    /// Opens the pane of a setting and highlights its row (or the row standing in for it while it is hidden).
    public func reveal(_ id: SettingID, visible: (SettingID) -> Bool = { _ in true }) {
        let entry = SettingsCatalog[id]
        pane = entry.pane
        var target = id
        if !visible(id), let fallback = entry.fallback { target = fallback }
        highlightToken += 1
        let token = highlightToken
        withAnimation(.easeOut(duration: 0.15)) { highlighted = target }
        let seconds = highlightSeconds
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, self.highlightToken == token else { return }
            withAnimation(.easeInOut(duration: 0.6)) { self.highlighted = nil }
        }
    }

    public func focusSearch() { searchFocusRequest += 1 }

    /// Clears the search and returns the sidebar to the pane list.
    public func clearSearch() { query = "" }

    // MARK: Keyboard (from the search field)

    /// Down/up arrow in the search field: moves through the results while searching, through
    /// the panes otherwise. Returns false when there was nothing to move.
    @discardableResult
    public func moveSelection(by delta: Int, visible: (SettingID) -> Bool = { _ in true }) -> Bool {
        if isSearching {
            let ids = results.map(\.id)
            guard !ids.isEmpty else { return false }
            let next: Int
            if let current = selectedResult, let i = ids.firstIndex(of: current) {
                next = min(max(i + delta, 0), ids.count - 1)
            } else {
                next = delta >= 0 ? 0 : ids.count - 1
            }
            choose(ids[next], visible: visible)
            return true
        }
        let panes = SettingsPane.allCases
        guard let i = panes.firstIndex(of: pane) else { return false }
        let next = min(max(i + delta, 0), panes.count - 1)
        guard next != i else { return false }
        pane = panes[next]
        return true
    }

    /// Return in the search field: opens the selected result (the first one if none is selected).
    @discardableResult
    public func activateSelection(visible: (SettingID) -> Bool = { _ in true }) -> Bool {
        guard isSearching else { return false }
        guard let id = selectedResult ?? results.first?.id else { return false }
        choose(id, visible: visible)
        return true
    }

    /// A result was chosen (click, arrow key or Return): select it, open its pane, highlight its row.
    public func choose(_ id: SettingID, visible: (SettingID) -> Bool = { _ in true }) {
        selectedResult = id
        reveal(id, visible: visible)
    }

    private func queryChanged() {
        if let selected = selectedResult, !results.contains(where: { $0.id == selected }) {
            selectedResult = nil
        }
        if !isSearching { selectedResult = nil }
    }
}
