import AppKit
import CleanCore
import Darwin
import Foundation

/// The file-system and LaunchServices questions detection asks. Every one is read-only; tests
/// inject fixtures.
public struct FileLookup: Sendable {
    public enum Kind: Equatable, Sendable {
        case directory
        case file(executable: Bool)
    }

    /// What is at `path` (symbolic links followed); nil when nothing is.
    public var kind: @Sendable (String) -> Kind?
    /// Names in a directory; empty when it cannot be listed.
    public var list: @Sendable (String) -> [String]
    /// Paths of the apps LaunchServices knows for a bundle identifier.
    public var apps: @Sendable (String) -> [String]

    public init(kind: @escaping @Sendable (String) -> Kind?,
                list: @escaping @Sendable (String) -> [String],
                apps: @escaping @Sendable (String) -> [String]) {
        self.kind = kind; self.list = list; self.apps = apps
    }

    /// The real file system and LaunchServices.
    public static let system = FileLookup(
        kind: { path in
            var st = stat()
            guard stat(path, &st) == 0 else { return nil }
            if (st.st_mode & S_IFMT) == S_IFDIR { return .directory }
            return .file(executable: access(path, X_OK) == 0)
        },
        list: { path in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] },
        apps: { bundleID in
            NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID).map(\.path)
        })
}

/// Finds developer tools the way a person would look: the app in /Applications (or wherever
/// LaunchServices knows it), the command in the usual Homebrew and user folders, and the tool's
/// data folders. Launches nothing and never asks a tool anything.
///
/// The folders searched for pnpm are exactly the PATH the cleaners run with (`ScriptRunner`), so
/// "installed" here means the pnpm cleaner can find it.
public struct ToolDetector: ToolDetecting {
    public let home: String
    public let lookup: FileLookup

    public init(home: String = SystemPermissionChecker.userHome, lookup: FileLookup = .system) {
        self.home = home
        self.lookup = lookup
    }

    /// Where a tool can be, for one Mac. Paths starting with `~/` are under the home folder.
    public struct Recipe: Sendable {
        public var bundleIDs: [String] = []
        public var appPaths: [String] = []
        public var executables: [String] = []
        /// Folders whose subfolders hold a `bin/<name>` (version managers: nvm).
        public var versionedBins: [(parent: String, name: String)] = []
        public var dataFolders: [String] = []
    }

    static let brewBins = ["/opt/homebrew/bin", "/usr/local/bin"]
    /// The cleaners' PATH (`ScriptRunner.searchPath`), user folders as `~/`.
    public static let cleanerPath = ["/opt/homebrew/bin", "/usr/local/bin", "~/.orbstack/bin", "~/Library/pnpm",
                                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func bins(_ dirs: [String], _ names: String...) -> [String] {
        names.flatMap { name in dirs.map { "\($0)/\(name)" } }
    }

    public static func recipe(_ tool: DevTool) -> Recipe {
        switch tool {
        case .xcode:
            return Recipe(bundleIDs: ["com.apple.dt.Xcode"],
                          appPaths: ["/Applications/Xcode.app", "/Applications/Xcode-beta.app", "~/Applications/Xcode.app"],
                          dataFolders: ["~/Library/Developer/Xcode/DerivedData", "~/Library/Developer/CoreSimulator",
                                        "~/Library/Developer/Xcode/Archives"])
        case .homebrew:
            return Recipe(executables: bins(brewBins, "brew"),
                          dataFolders: ["~/Library/Caches/Homebrew"])
        case .pnpm:
            return Recipe(executables: bins(cleanerPath, "pnpm"),
                          dataFolders: ["~/Library/pnpm/store", "~/Library/Caches/pnpm"])
        case .npm:
            return Recipe(executables: bins(brewBins + ["~/.volta/bin"], "npm"),
                          versionedBins: [("~/.nvm/versions/node", "npm")],
                          dataFolders: ["~/.npm"])
        case .bun:
            return Recipe(executables: bins(["~/.bun/bin"] + brewBins, "bun"),
                          dataFolders: ["~/.bun/install/cache"])
        case .yarn:
            return Recipe(executables: bins(brewBins + ["~/.yarn/bin"], "yarn"),
                          versionedBins: [("~/.nvm/versions/node", "yarn")],
                          dataFolders: ["~/Library/Caches/Yarn"])
        case .orbstack:
            return Recipe(bundleIDs: ["dev.kdrag0n.MacVirt"],
                          appPaths: ["/Applications/OrbStack.app", "~/Applications/OrbStack.app"],
                          executables: ["~/.orbstack/bin/orbctl"],
                          dataFolders: ["~/.orbstack"])
        case .docker:
            // The app only: OrbStack also provides a `docker` command.
            return Recipe(bundleIDs: ["com.docker.docker"],
                          appPaths: ["/Applications/Docker.app", "~/Applications/Docker.app"])
        case .mole:
            return Recipe(executables: MoleLocator.defaultCandidates(home: "~"),
                          dataFolders: ["~/.config/mole"])
        }
    }

    public func detect() async -> Detected { detectNow() }

    /// The detection itself (synchronous: a few dozen stat calls).
    public func detectNow() -> Detected {
        var tools: [DevTool: DetectedTool] = [:]
        for tool in DevTool.allCases {
            let found = find(tool)
            if found.isInstalled || !found.dataFolders.isEmpty { tools[tool] = found }
        }
        return Detected(tools: tools)
    }

    func expand(_ path: String) -> String {
        path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }

    func find(_ tool: DevTool) -> DetectedTool {
        let r = Self.recipe(tool)
        var result = DetectedTool(tool: tool)
        let isApp: (String) -> Bool = { lookup.kind($0) == .directory && $0.hasSuffix(".app") }
        result.app = r.appPaths.map(expand).first(where: isApp)
            ?? r.bundleIDs.lazy.flatMap { lookup.apps($0) }.first(where: isApp)
        result.executable = r.executables.map(expand).first { lookup.kind($0) == .file(executable: true) }
        if result.executable == nil {
            for (parent, name) in r.versionedBins {
                let dir = expand(parent)
                let found = lookup.list(dir).sorted().reversed()
                    .map { "\(dir)/\($0)/bin/\(name)" }
                    .first { lookup.kind($0) == .file(executable: true) }
                if let found { result.executable = found; break }
            }
        }
        result.dataFolders = r.dataFolders.map(expand).filter { lookup.kind($0) == .directory }
        return result
    }
}
