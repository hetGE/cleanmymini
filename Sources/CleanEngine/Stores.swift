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
