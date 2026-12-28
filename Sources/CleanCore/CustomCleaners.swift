import Foundation

// User-defined cleaners (0.5). They are stored in `Settings.customCleaners`, take part in the
// registry (`CleanerRegistry.install`) after the built-ins and before Mole, and always run as the
// user, in the app: never through the root helper, whose fixed path list is unchanged.
//
// Two kinds:
// - Empty a folder (the default): the items directly inside one folder are removed, optionally
//   only those older than N days or matching a simple name pattern. `CustomFolderRules` refuses
//   dangerous folders, when the cleaner is saved and again before every run, on the real path.
// - Run a command: one command line, run with `/bin/zsh -f -c` as the user from the home folder.
//   It is never part of automatic cleaning until the user has run it once by hand.

/// What a custom cleaner does.
public enum CustomCleanerKind: String, Codable, Sendable, CaseIterable {
    case emptyFolder
    case command

    public var title: String {
        switch self {
        case .emptyFolder: "Empty a folder"
        case .command: "Run a command"
        }
    }
}

public struct CustomCleaner: Codable, Equatable, Sendable, Identifiable {
    /// "custom-" + 8 hex digits; stable for the cleaner's life (settings, history, log file name).
    public var id: CleanerID
    public var name: String
    public var kind: CustomCleanerKind
    // Empty a folder
    /// As the user typed or chose it ("~/.gradle/caches"); checked by `CustomFolderRules`.
    public var folder: String
    /// Only items older than this many days (by their newest modification date); nil: every item.
    public var olderThanDays: Int?
    /// Only items whose name matches this pattern ("*.log"); nil: every item.
    public var namePattern: String?
    /// The user confirmed the folder is a build folder although it is the root of a git working tree.
    public var isBuildFolder: Bool
    // Run a command
    public var command: String
    /// Run by Preview only, never by a clean; its output is shown as it is.
    public var previewCommand: String?
    public var timeoutMinutes: Int
    /// A run started by hand finished successfully since the command last changed. Until then the
    /// cleaner is left out of automatic cleaning.
    public var ranByHand: Bool
    // Both
    /// Busy while a process with one of these names runs (the app asks first, as for built-ins).
    public var busyProcessNames: [String]

    public static let maximumCount = 20
    public static let defaultTimeoutMinutes = 10
    public static let timeoutRange: ClosedRange<Int> = 1...120
    public static let ageRange: ClosedRange<Int> = 1...3650

    public init(id: CleanerID = CustomCleaner.newID(), name: String, kind: CustomCleanerKind = .emptyFolder,
                folder: String = "", olderThanDays: Int? = nil, namePattern: String? = nil, isBuildFolder: Bool = false,
                command: String = "", previewCommand: String? = nil, timeoutMinutes: Int = CustomCleaner.defaultTimeoutMinutes,
                ranByHand: Bool = false, busyProcessNames: [String] = []) {
        self.id = id; self.name = name; self.kind = kind; self.folder = folder; self.olderThanDays = olderThanDays
        self.namePattern = namePattern; self.isBuildFolder = isBuildFolder; self.command = command
        self.previewCommand = previewCommand; self.timeoutMinutes = timeoutMinutes; self.ranByHand = ranByHand
        self.busyProcessNames = busyProcessNames
    }

    /// A fresh id that no other cleaner has ("custom-1a2b3c4d").
    public static func newID() -> CleanerID {
        CleanerID("custom-" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased())
    }

    /// Ids of custom cleaners start with this, so command-line flags can name them before the settings load.
    public static let idPrefix = "custom-"

    enum CodingKeys: String, CodingKey {
        case id, name, kind, folder, olderThanDays, namePattern, isBuildFolder, command, previewCommand,
             timeoutMinutes, ranByHand, busyProcessNames
    }

    /// Every key but the id and the name is optional, so a cleaner saved by a later version (or a
    /// hand-written recipe) still loads. An unknown kind fails the decoding of this cleaner only.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(CleanerID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(CustomCleanerKind.self, forKey: .kind) ?? .emptyFolder
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
        olderThanDays = try c.decodeIfPresent(Int.self, forKey: .olderThanDays)
        namePattern = try c.decodeIfPresent(String.self, forKey: .namePattern)
        isBuildFolder = try c.decodeIfPresent(Bool.self, forKey: .isBuildFolder) ?? false
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        previewCommand = try c.decodeIfPresent(String.self, forKey: .previewCommand)
        timeoutMinutes = try c.decodeIfPresent(Int.self, forKey: .timeoutMinutes) ?? Self.defaultTimeoutMinutes
        ranByHand = try c.decodeIfPresent(Bool.self, forKey: .ranByHand) ?? false
        busyProcessNames = try c.decodeIfPresent([String].self, forKey: .busyProcessNames) ?? []
    }

    /// The settings row and panel subtitle: the folder, or the command.
    public var summary: String {
        switch kind {
        case .emptyFolder:
            var s = folder.isEmpty ? "No folder" : folder
            if let d = olderThanDays { s += ", items older than \(d) day\(d == 1 ? "" : "s")" }
            if let p = namePattern, !p.isEmpty { s += ", names like \(p)" }
            return s
        case .command:
            return command.isEmpty ? "No command" : command.replacingOccurrences(of: "\n", with: " ")
        }
    }

    /// May take part in automatic cleaning (a command must have been run once by hand).
    public var allowedInAutomaticCleaning: Bool { kind == .emptyFolder || ranByHand }

    /// The parts that decide what a command does changed: it must be run by hand again.
    public func commandChanged(from old: CustomCleaner) -> Bool {
        kind != old.kind || (kind == .command && command != old.command)
    }

    /// Process names, trimmed, without empties or repeats ("gradle, java" → ["gradle", "java"]).
    public static func parseProcessNames(_ text: String) -> [String] {
        var out: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
            let name = part.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !out.contains(name) { out.append(name) }
        }
        return out
    }

    /// Checks that do not depend on the file system: a name, a folder or command, sane numbers.
    /// The folder itself is checked by `CustomFolderRules`.
    public func basicProblem() -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the cleaner a name." }
        if name.count > 60 { return "Keep the name under 60 characters." }
        switch kind {
        case .emptyFolder:
            if folder.trimmingCharacters(in: .whitespaces).isEmpty { return "Choose the folder to empty." }
            if let d = olderThanDays, !Self.ageRange.contains(d) { return "The age must be between 1 and 3650 days." }
            if let p = namePattern {
                if p.contains("/") { return "A name pattern matches names only, so it cannot contain /." }
                if p.count > 100 { return "Keep the name pattern under 100 characters." }
            }
        case .command:
            if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter the command to run." }
            if command.utf8.count > 4000 { return "Keep the command under 4000 characters." }
            if command.contains("\0") || (previewCommand ?? "").contains("\0") { return "The command contains a null character." }
            if !Self.timeoutRange.contains(timeoutMinutes) { return "The time limit must be between 1 and 120 minutes." }
        }
        for n in busyProcessNames where n.contains("/") || n.count > 64 {
            return "Process names are names only, like gradle or java (no paths)."
        }
        return nil
    }
}

// MARK: - Recipes (export / import)

/// The small file a custom cleaner is shared as (`.cleanmymini-recipe`, JSON). It never carries
/// an id or whether a command was run by hand: an imported cleaner always starts unproven.
public struct CustomCleanerRecipe: Codable, Equatable, Sendable {
    public static let fileExtension = "cleanmymini-recipe"
    public static let formatName = "cleanmymini-recipe"
    public static let currentVersion = 1

    public struct Entry: Codable, Equatable, Sendable {
        public var name: String
        public var kind: CustomCleanerKind
        public var folder: String?
        public var olderThanDays: Int?
        public var namePattern: String?
        public var isBuildFolder: Bool?
        public var command: String?
        public var previewCommand: String?
        public var timeoutMinutes: Int?
        public var busyProcessNames: [String]?
        public var minimumMB: Int?
    }

    public var format: String
    public var version: Int
    public var cleaners: [Entry]

    public init(cleaners: [CustomCleaner], minimums: [CleanerID: Int64] = [:]) {
        format = Self.formatName
        version = Self.currentVersion
        self.cleaners = cleaners.map { c in
            Entry(name: c.name, kind: c.kind,
                  folder: c.kind == .emptyFolder ? c.folder : nil,
                  olderThanDays: c.kind == .emptyFolder ? c.olderThanDays : nil,
                  namePattern: c.kind == .emptyFolder ? c.namePattern : nil,
                  isBuildFolder: c.kind == .emptyFolder && c.isBuildFolder ? true : nil,
                  command: c.kind == .command ? c.command : nil,
                  previewCommand: c.kind == .command ? c.previewCommand : nil,
                  timeoutMinutes: c.kind == .command ? c.timeoutMinutes : nil,
                  busyProcessNames: c.busyProcessNames.isEmpty ? nil : c.busyProcessNames,
                  minimumMB: minimums[c.id].map { Int($0 / 1_000_000) })
        }
    }

    public enum ReadError: Error, Equatable, CustomStringConvertible {
        case notARecipe
        case newerVersion(Int)
        case empty
        case tooMany(Int)
        public var description: String {
            switch self {
            case .notARecipe: "This file is not a CleanMyMini recipe."
            case .newerVersion(let v): "This recipe was made by a newer version of CleanMyMini (format \(v))."
            case .empty: "This recipe holds no cleaners."
            case .tooMany(let n): "This recipe holds \(n) cleaners; at most \(CustomCleaner.maximumCount) fit."
            }
        }
    }

    public static func read(_ data: Data) throws -> CustomCleanerRecipe {
        guard data.count < 1_000_000,
              let recipe = try? JSONDecoder().decode(CustomCleanerRecipe.self, from: data),
              recipe.format == formatName else { throw ReadError.notARecipe }
        if recipe.version > currentVersion { throw ReadError.newerVersion(recipe.version) }
        if recipe.cleaners.isEmpty { throw ReadError.empty }
        if recipe.cleaners.count > CustomCleaner.maximumCount { throw ReadError.tooMany(recipe.cleaners.count) }
        return recipe
    }

    public func data() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data()
    }

    /// The cleaners this recipe would add: fresh ids, commands not yet run by hand.
    public func importedCleaners() -> [(cleaner: CustomCleaner, minimumBytes: Int64?)] {
        cleaners.map { e in
            let c = CustomCleaner(name: String(e.name.prefix(60)), kind: e.kind, folder: e.folder ?? "",
                                  olderThanDays: e.olderThanDays, namePattern: e.namePattern,
                                  isBuildFolder: e.isBuildFolder ?? false, command: e.command ?? "",
                                  previewCommand: e.previewCommand,
                                  timeoutMinutes: e.timeoutMinutes ?? CustomCleaner.defaultTimeoutMinutes,
                                  ranByHand: false, busyProcessNames: e.busyProcessNames ?? [])
            return (c, e.minimumMB.flatMap { $0 > 0 ? Int64($0) * 1_000_000 : nil })
        }
    }
}

// MARK: - Mole keep list

/// Paths the user wants Mole to keep: added to Mole's whitelist for each Mole run, with the
/// Trash protection, and removed right after. Adding a whitelist entry can only make Mole remove less.
public enum MoleKeepPaths {
    public static let maximumCount = 50

    /// The problem with one line, or nil when it can be used.
    public static func problem(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        if !(t.hasPrefix("/") || t.hasPrefix("~/")) { return "\(t): start with / or ~/" }
        if t.count > 1024 || t.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return "\(t): not a usable path"
        }
        // Mole drops such whitelist lines without a word ("Path traversal not allowed",
        // "Consecutive slashes"), so the path would not be kept at all.
        if t.contains("..") { return "\(t): Mole ignores paths with .. in them" }
        if t.contains("//") { return "\(t): Mole ignores paths with // in them" }
        return nil
    }

    /// Trimmed, usable lines without repeats, at most `maximumCount`.
    public static func cleaned(_ lines: [String]) -> [String] {
        var out: [String] = []
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, problem(t) == nil, !out.contains(t) else { continue }
            out.append(t)
            if out.count == maximumCount { break }
        }
        return out
    }
}
