import Foundation

// What is on this Mac: developer tools the app can clean after, found read-only (app bundles,
// executables in the usual places, data folders). Nothing is launched to find them.

/// A tool the app looks for. Order = display order.
public enum DevTool: String, CaseIterable, Codable, Sendable, Identifiable {
    case xcode, homebrew, pnpm, npm, bun, yarn, orbstack, docker, mole
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .xcode: "Xcode"
        case .homebrew: "Homebrew"
        case .pnpm: "pnpm"
        case .npm: "npm"
        case .bun: "Bun"
        case .yarn: "Yarn"
        case .orbstack: "OrbStack"
        case .docker: "Docker Desktop"
        case .mole: "Mole"
        }
    }
}

/// Where one tool was found. A tool counts as installed when its app or an executable exists;
/// data folders alone (left behind by an uninstalled tool) do not make it installed.
public struct DetectedTool: Codable, Equatable, Sendable {
    public var tool: DevTool
    /// The app bundle, when the tool is an app (Xcode, OrbStack, Docker Desktop).
    public var app: String?
    /// The first executable found.
    public var executable: String?
    /// Data folders of the tool that exist (caches, stores).
    public var dataFolders: [String]

    public init(tool: DevTool, app: String? = nil, executable: String? = nil, dataFolders: [String] = []) {
        self.tool = tool; self.app = app; self.executable = executable; self.dataFolders = dataFolders
    }

    public var isInstalled: Bool { app != nil || executable != nil }
}

/// The result of one detection. Only tools with some trace on this Mac are in `tools`.
public struct Detected: Codable, Equatable, Sendable {
    public var tools: [DevTool: DetectedTool]
    public init(tools: [DevTool: DetectedTool] = [:]) { self.tools = tools }

    /// A detection that found everything (tests and code paths that must not hide a cleaner).
    public static let everything = Detected(tools: Dictionary(uniqueKeysWithValues: DevTool.allCases.map {
        ($0, DetectedTool(tool: $0, executable: "/\($0.rawValue)"))
    }))

    public func isInstalled(_ tool: DevTool) -> Bool { tools[tool]?.isInstalled ?? false }

    /// Installed tools, in display order.
    public var installed: [DevTool] { DevTool.allCases.filter(isInstalled) }

    /// Tools that are not installed but left data folders behind.
    public var leftovers: [DevTool] {
        DevTool.allCases.filter { !isInstalled($0) && !(tools[$0]?.dataFolders.isEmpty ?? true) }
    }

    /// nil when `cleaner` can run as far as detection knows; otherwise "pnpm is not installed".
    public func unavailableReason(_ cleaner: CleanerID) -> String? {
        guard let tool = cleaner.requiredTool, !isInstalled(tool) else { return nil }
        return Self.notInstalled(tool)
    }

    /// The cleaners that make sense here: the built-in macOS ones, and those whose tool is installed.
    public var proposedCleaners: [CleanerID] {
        CleanerID.allCases.filter { unavailableReason($0) == nil }
    }

    /// "Mole is not installed" (the wording `AppState.unavailable` uses for every missing tool).
    public static func notInstalled(_ tool: DevTool) -> String { "\(tool.title) is not installed" }
}

extension CleanerID {
    /// The tool a cleaner works on; nil for the macOS cleaners, which every Mac has.
    public var requiredTool: DevTool? {
        switch self {
        case .powerlog, .appleAI: nil
        case .pnpm: .pnpm
        case .orbstack: .orbstack
        case .mole: .mole
        }
    }
}

/// Finds what is on this Mac. Read-only: looks at files and LaunchServices, launches nothing.
public protocol ToolDetecting: Sendable {
    func detect() async -> Detected
}
