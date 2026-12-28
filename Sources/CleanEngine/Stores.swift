import Foundation
import CleanCore

/// Settings as one JSON blob in UserDefaults. Missing keys fall back to defaults,
/// corrupt data yields `Settings()`.
public final class UserDefaultsSettingsStore: SettingsStoring, @unchecked Sendable {
    public static let defaultKey = "CleanMyMini.settings.v1"
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = UserDefaultsSettingsStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> Settings {
        guard let data = defaults.data(forKey: key) else { return Settings() }
        if let s = try? JSONDecoder().decode(Settings.self, from: data) { return s }
        // Tolerate missing/extra keys: overlay stored values onto the defaults.
        guard let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defData = try? JSONEncoder().encode(Settings()),
              var merged = (try? JSONSerialization.jsonObject(with: defData)) as? [String: Any]
        else { return Settings() }
        // A blob saved before `knownCleaners` existed must not pick up the defaults' full list,
        // or cleaners added since would never be turned on (Settings' decoder migrates them).
        if stored["knownCleaners"] == nil { merged.removeValue(forKey: "knownCleaners") }
        // Likewise a blob without `orbMode` keeps the old default (full reset), not the new one.
        if stored["orbMode"] == nil { merged.removeValue(forKey: "orbMode") }
        for (k, v) in stored where merged[k] != nil || k == "stopAtTargetGB" {
            var trial = merged
            trial[k] = v
            if let d = try? JSONSerialization.data(withJSONObject: trial),
               (try? JSONDecoder().decode(Settings.self, from: d)) != nil {
                merged = trial
            }
        }
        guard let d = try? JSONSerialization.data(withJSONObject: merged),
              let s = try? JSONDecoder().decode(Settings.self, from: d) else { return Settings() }
        return s
    }

    public var hasSavedSettings: Bool { defaults.object(forKey: key) != nil }

    public func save(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Run history as JSON lines. Bad lines are skipped; at most `maxRecords` are kept.
public final class FileHistoryStore: HistoryStoring, @unchecked Sendable {
    public let fileURL: URL
    public let maxRecords: Int
    private let lock = NSLock()

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppIdentity.appSupportFolderName, isDirectory: true)
    }

    public init(directory: URL = FileHistoryStore.defaultDirectory, maxRecords: Int = 500) {
        self.fileURL = directory.appendingPathComponent("history.jsonl")
        self.maxRecords = maxRecords
    }

    private func readLines() -> [String] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    public func append(_ record: RunRecord) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(record),
              let line = String(data: data, encoding: .utf8) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lines = readLines()
        lines.append(line)
        if lines.count > maxRecords { lines = Array(lines.suffix(maxRecords)) }
        let out = lines.joined(separator: "\n") + "\n"
        try? Data(out.utf8).write(to: fileURL, options: .atomic)
    }

    public func recent(limit: Int) -> [RunRecord] {
        lock.lock(); defer { lock.unlock() }
        let decoder = JSONDecoder()
        let records = readLines().compactMap { try? decoder.decode(RunRecord.self, from: Data($0.utf8)) }
        return Array(records.reversed().prefix(max(0, limit)))
    }
}

/// Last log of each cleaner, one JSON file per cleaner (`<cleaner>.json`) in `directory`.
/// Each save replaces the file atomically; files that cannot be read or decoded are ignored.
public final class FileLogStore: LogStoring, @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()

    /// `~/Library/Application Support/CleanMyMini/logs`, next to history.jsonl.
    public static var defaultDirectory: URL {
        FileHistoryStore.defaultDirectory.appendingPathComponent("logs", isDirectory: true)
    }

    public init(directory: URL = FileLogStore.defaultDirectory) {
        self.directory = directory
    }

    public func fileURL(for cleaner: CleanerID) -> URL {
        directory.appendingPathComponent("\(cleaner.rawValue).json")
    }

    public func loadAll() -> [CleanerID: CleanerLog] {
        lock.lock(); defer { lock.unlock() }
        var out: [CleanerID: CleanerLog] = [:]
        let decoder = JSONDecoder()
        for id in CleanerID.allCases {
            guard let data = try? Data(contentsOf: fileURL(for: id)),
                  let log = try? decoder.decode(CleanerLog.self, from: data),
                  log.cleaner == id else { continue }
            out[id] = log
        }
        return out
    }

    public func save(_ log: CleanerLog) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(log) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(for: log.cleaner), options: .atomic)
    }
}

/// Logs kept in memory only: dry runs (so they never overwrite the real logs) and tests.
public final class InMemoryLogStore: LogStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var logs: [CleanerID: CleanerLog]
    private var saveCount = 0

    public init(_ logs: [CleanerID: CleanerLog] = [:]) { self.logs = logs }

    public func loadAll() -> [CleanerID: CleanerLog] {
        lock.lock(); defer { lock.unlock() }
        return logs
    }

    public func save(_ log: CleanerLog) {
        lock.lock(); defer { lock.unlock() }
        logs[log.cleaner] = log
        saveCount += 1
    }

    /// Number of `save` calls so far.
    public var saves: Int {
        lock.lock(); defer { lock.unlock() }
        return saveCount
    }
}
