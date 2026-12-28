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
        for (k, v) in stored where merged[k] != nil || k == "stopAtTargetGB" || k == "scheduleLastSlot" {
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

/// A small JSON file written atomically (totals, free-space trend). A file that cannot be read or
/// decoded counts as missing: the caller starts over, the app does not stop.
final class JSONFile<Value: Codable>: @unchecked Sendable {
    let fileURL: URL
    private let lock = NSLock()

    init(_ fileURL: URL) { self.fileURL = fileURL }

    func load() -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(Value.self, from: data)
    }

    func save(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// `totals.json` next to `history.jsonl`: what every clean freed, kept when the history is trimmed.
public final class FileTotalsStore: TotalsStoring, @unchecked Sendable {
    private let file: JSONFile<CleaningTotals>
    public var fileURL: URL { file.fileURL }

    public init(directory: URL = FileHistoryStore.defaultDirectory) {
        file = JSONFile(directory.appendingPathComponent("totals.json"))
    }

    public func load() -> CleaningTotals? { file.load() }
    public func save(_ totals: CleaningTotals) { file.save(totals) }
}

/// `trend.json` next to `history.jsonl`: free space about once an hour, bounded by `TrendRules`.
public final class FileTrendStore: TrendStoring, @unchecked Sendable {
    struct Payload: Codable {
        var version: Int = 1
        var samples: [FreeSpaceSample]
    }
    private let file: JSONFile<Payload>
    public var fileURL: URL { file.fileURL }

    public init(directory: URL = FileHistoryStore.defaultDirectory) {
        file = JSONFile(directory.appendingPathComponent("trend.json"))
    }

    /// Readings, oldest first; none when the file is missing or damaged.
    public func load() -> [FreeSpaceSample] {
        (file.load()?.samples ?? []).sorted { $0.date < $1.date }
    }

    public func save(_ samples: [FreeSpaceSample]) { file.save(Payload(samples: samples)) }
}

/// Totals and trend kept in memory (tests).
public final class InMemoryTotalsStore: TotalsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: CleaningTotals?
    public init(_ value: CleaningTotals? = nil) { self.value = value }
    public func load() -> CleaningTotals? { lock.lock(); defer { lock.unlock() }; return value }
    public func save(_ totals: CleaningTotals) { lock.lock(); value = totals; lock.unlock() }
}

public final class InMemoryTrendStore: TrendStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [FreeSpaceSample]
    private var saveCount = 0
    public init(_ samples: [FreeSpaceSample] = []) { self.samples = samples }
    public func load() -> [FreeSpaceSample] { lock.lock(); defer { lock.unlock() }; return samples }
    public func save(_ s: [FreeSpaceSample]) { lock.lock(); samples = s; saveCount += 1; lock.unlock() }
    public var saves: Int { lock.lock(); defer { lock.unlock() }; return saveCount }
}
