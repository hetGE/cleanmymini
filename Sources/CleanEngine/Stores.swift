import Foundation
import os
import CleanCore

private let storeLog = Logger(subsystem: AppIdentity.bundleID, category: "store")

/// Settings as one JSON blob in UserDefaults. Missing keys fall back to defaults, a bad value
/// costs its own key only. A blob that cannot be read at all yields the defaults of an existing
/// install (`unreadableFallback`), and the first save keeps the damaged blob under `unreadableKey`.
public final class UserDefaultsSettingsStore: SettingsStoring, @unchecked Sendable {
    public static let defaultKey = "CleanMyMini.settings.v1"
    /// The first blob that could not be read, kept when it is replaced (support can look at it).
    public static let unreadableKey = "CleanMyMini.settings.v1.unreadable"
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    /// A save the preferences system did not keep (the disk was full); written again by `retryPendingSave`.
    private var pending: Data?

    public init(defaults: UserDefaults = .standard, key: String = UserDefaultsSettingsStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    /// What an unreadable blob loads as: it was saved by an existing install, so the cleaners
    /// added since 0.4 stay off (and are announced) rather than switched on unasked.
    public static func unreadableFallback() -> Settings {
        var s = Settings()
        s.applyUpgradeDefaults()
        return s
    }

    public func load() -> Settings {
        guard let data = defaults.data(forKey: key) else {
            return defaults.object(forKey: key) == nil ? Settings() : Self.unreadableFallback()
        }
        if let s = try? JSONDecoder().decode(Settings.self, from: data) { return s }
        // Tolerate missing/extra keys: overlay stored values onto the defaults.
        guard let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defData = try? JSONEncoder().encode(Settings()),
              var merged = (try? JSONSerialization.jsonObject(with: defData)) as? [String: Any]
        else { return Self.unreadableFallback() }
        // A blob saved before `knownCleaners` existed must not pick up the defaults' full list,
        // or cleaners added since would never be turned on (Settings' decoder migrates them).
        if stored["knownCleaners"] == nil { merged.removeValue(forKey: "knownCleaners") }
        // Likewise a blob without `orbMode` keeps the old default (full reset), not the new one.
        if stored["orbMode"] == nil { merged.removeValue(forKey: "orbMode") }
        // Every stored key is tried (also keys a later version wrote: they are kept, not used).
        for (k, v) in stored {
            var trial = merged
            trial[k] = v
            if let d = try? JSONSerialization.data(withJSONObject: trial),
               (try? JSONDecoder().decode(Settings.self, from: d)) != nil {
                merged = trial
            }
        }
        guard let d = try? JSONSerialization.data(withJSONObject: merged),
              let s = try? JSONDecoder().decode(Settings.self, from: d) else { return Self.unreadableFallback() }
        return s
    }

    private static func isReadable(_ value: Any) -> Bool {
        guard let data = value as? Data else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    public var hasSavedSettings: Bool { defaults.object(forKey: key) != nil }

    public func save(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        lock.lock(); defer { lock.unlock() }
        if let old = defaults.object(forKey: key), !Self.isReadable(old), defaults.object(forKey: Self.unreadableKey) == nil {
            defaults.set(old, forKey: Self.unreadableKey)
            storeLog.error("settings could not be read; the old value is kept under \(Self.unreadableKey, privacy: .public)")
        }
        write(data)
    }

    /// Writes again a save that was not kept (the disk was full then). Cheap when there is none.
    public func retryPendingSave() {
        lock.lock(); defer { lock.unlock() }
        if let data = pending { write(data) }
    }

    /// The preferences system drops a value it cannot write to disk and reads back the old one,
    /// without an error: read back to notice, and keep the value to write again later.
    private func write(_ data: Data) {
        defaults.set(data, forKey: key)
        if defaults.data(forKey: key) == data {
            pending = nil
        } else {
            if pending == nil { storeLog.error("settings were not saved (disk full?); will retry") }
            pending = data
        }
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

    /// Lines that could not be written (the disk was full): written with the next append, and
    /// returned by `recent` meanwhile, so the clean shows in History.
    private var pending: [String] = []

    public func append(_ record: RunRecord) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(record),
              let line = String(data: data, encoding: .utf8) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let new = pending + [line]
        withFileLock {
            var lines = readLines()
            lines += new
            if lines.count > maxRecords { lines = Array(lines.suffix(maxRecords)) }
            let out = lines.joined(separator: "\n") + "\n"
            do {
                try Data(out.utf8).write(to: fileURL, options: .atomic)
                pending = []
            } catch {
                // The whole file does not fit twice: add just the new lines in place (a block).
                if appendInPlace(new) {
                    pending = []
                } else {
                    pending = new
                    storeLog.error("history not written (\(error.localizedDescription, privacy: .public)); kept for the next clean")
                }
            }
        }
    }

    /// Appends `lines` to the end of the file; on any failure the file is cut back to its old length.
    private func appendInPlace(_ lines: [String]) -> Bool {
        guard let h = try? FileHandle(forUpdating: fileURL) else { return false }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd() else { return false }
        var text = lines.joined(separator: "\n") + "\n"
        if end > 0, (try? h.seek(toOffset: end - 1)) != nil, let last = try? h.read(upToCount: 1), last != Data("\n".utf8) {
            text = "\n" + text                            // a half-written last line stays on its own
        }
        do {
            try h.seek(toOffset: end)
            try h.write(contentsOf: Data(text.utf8))
            try h.synchronize()
            return true
        } catch {
            try? h.truncate(atOffset: end)
            return false
        }
    }

    /// Serialises read-modify-write with other processes (another copy of the app) on the folder.
    private func withFileLock(_ body: () -> Void) {
        let fd = open(fileURL.deletingLastPathComponent().path, O_RDONLY)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        body()
    }

    public func recent(limit: Int) -> [RunRecord] {
        lock.lock(); defer { lock.unlock() }
        let decoder = JSONDecoder()
        let records = (readLines() + pending).compactMap { try? decoder.decode(RunRecord.self, from: Data($0.utf8)) }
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
        init(samples: [FreeSpaceSample]) { self.samples = samples }
        /// A damaged reading costs only itself, not the 90 days around it.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
            samples = try c.decode([Lossy].self, forKey: .samples).compactMap(\.sample)
        }
        private struct Lossy: Decodable {
            var sample: FreeSpaceSample?
            init(from decoder: Decoder) throws { sample = try? FreeSpaceSample(from: decoder) }
        }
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
