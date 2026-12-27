import Foundation

/// The things macOS has to allow before every cleaner can work. Order = display order.
public enum PermissionID: String, CaseIterable, Codable, Sendable, Identifiable {
    case rootHelper        // SMAppService daemon, approved in Login Items & Extensions
    case helperFullDisk    // the root helper can reach the power log and the AI model bundles
    case appFullDisk       // the app can reach the user-level Apple AI data (~/Library/Biome …)
    case notifications     // needed to ask before cleaning when something is busy
    case launchAtLogin
    public var id: String { rawValue }
}

public enum PermissionState: String, Codable, Sendable {
    case granted
    case needsAction       // the user has to do something; `PermissionActions.fix` starts it
    case waitingApproval   // requested; waiting for the user to flip a switch in System Settings
    case notNeeded         // checked, and nothing this permission protects is blocked (or the feature is off)
    case unknown           // cannot be checked yet (e.g. helper access before the helper runs)
}

public struct PermissionItem: Equatable, Codable, Sendable, Identifiable {
    public var id: PermissionID
    public var state: PermissionState
    /// One factual line about what was observed, e.g. "Cannot list ~/Library/Biome". nil when there is nothing to add.
    public var detail: String?
    public init(id: PermissionID, state: PermissionState, detail: String? = nil) {
        self.id = id; self.state = state; self.detail = detail
    }
}

public struct PermissionReport: Equatable, Codable, Sendable {
    public var items: [PermissionItem]      // one per PermissionID, in allCases order
    public var checkedAt: Date
    public init(items: [PermissionItem], checkedAt: Date) { self.items = items; self.checkedAt = checkedAt }

    public subscript(id: PermissionID) -> PermissionItem? { items.first { $0.id == id } }

    /// Items the user still has to act on. `unknown` and `notNeeded` do not count.
    public var outstanding: [PermissionItem] {
        items.filter { $0.state == .needsAction || $0.state == .waitingApproval }
    }
    public var isComplete: Bool { outstanding.isEmpty }
}

/// Read-only check of every permission. Must never prompt, register, or change anything.
public protocol PermissionChecking: Sendable {
    func check(settings: Settings) async -> PermissionReport
}

/// What the permissions interface can ask for. Implemented in the app target.
@MainActor
public protocol PermissionActions: AnyObject {
    /// Re-check now and publish to `AppState.permissions`.
    func refreshPermissions()
    /// Start the fix for one item: register the helper, show the system prompt, or open the
    /// exact System Settings pane. Never changes a setting on the user's behalf beyond that.
    func fix(_ id: PermissionID)
    /// Reveal the app in Finder (for dragging into the Full Disk Access list).
    func revealAppInFinder()
}
