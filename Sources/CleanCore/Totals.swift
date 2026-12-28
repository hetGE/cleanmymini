import Foundation

// MARK: - What the app has freed (0.6)

extension RunRecord {
    /// What this clean freed: the free-space gain across the whole run, or when that is not positive
    /// (something else wrote to the disk meanwhile), the sum of the steps' own gains. The figure
    /// History has always shown.
    public var freedBytes: Int64 {
        let diff = freeBytesAfter - freeBytesBefore
        if diff > 0 { return diff }
        return max(0, results.reduce(0) { $0 + max(0, $1.freedBytes) })
    }
}

/// Running totals of every clean, kept next to the history so they outlive its trimming (the
/// history keeps the newest 500 cleans). Built from the history the first time; afterwards each
/// clean is added as it is recorded. Figures are the same measurements History shows.
public struct CleaningTotals: Codable, Equatable, Sendable {
    public struct PerCleaner: Codable, Equatable, Sendable {
        public var freedBytes: Int64 = 0
        /// Cleans in which this cleaner ran successfully.
        public var runs: Int = 0
        /// The name the cleaner had in its latest clean (the user's own cleaners), nil for built-ins.
        public var name: String? = nil
        public init(freedBytes: Int64 = 0, runs: Int = 0, name: String? = nil) {
            self.freedBytes = freedBytes; self.runs = runs; self.name = name
        }
    }

    public var version: Int = 1
    /// The first clean counted (the oldest one the history still had when the totals were built).
    public var since: Date?
    /// The newest clean counted: history records after it are added when the totals are loaded.
    public var through: Date?
    public var freedBytes: Int64 = 0
    public var cleans: Int = 0
    public var perCleaner: [String: PerCleaner] = [:]
    /// Cleans counted by what started them (`RunTrigger` raw values).
    public var byTrigger: [String: Int] = [:]

    public init() {}

    public var isEmpty: Bool { cleans == 0 }

    /// Adds one clean.
    public mutating func add(_ r: RunRecord) {
        cleans += 1
        freedBytes += r.freedBytes
        byTrigger[r.trigger.rawValue, default: 0] += 1
        if since.map({ r.date < $0 }) ?? true { since = r.date }
        if through.map({ r.date > $0 }) ?? true { through = r.date }
        for result in r.results where result.outcome == .success {
            var p = perCleaner[result.cleaner.rawValue] ?? PerCleaner()
            p.freedBytes += max(0, result.freedBytes)
            p.runs += 1
            if let name = result.name { p.name = name }
            perCleaner[result.cleaner.rawValue] = p
        }
    }

    /// Totals of `records` (any order).
    public static func of(_ records: [RunRecord]) -> CleaningTotals {
        var t = CleaningTotals()
        for r in records.sorted(by: { $0.date < $1.date }) { t.add(r) }
        return t
    }

    /// These totals with every record of `history` newer than `through` added (records the totals
    /// missed: the app quit between writing the history and the totals).
    public func catchingUp(with history: [RunRecord]) -> CleaningTotals {
        var t = self
        for r in history.sorted(by: { $0.date < $1.date }) where through.map({ r.date > $0 }) ?? true {
            t.add(r)
        }
        return t
    }

    /// Per-cleaner totals, largest first (cleaners that freed nothing last).
    public var cleanersByFreed: [(CleanerID, PerCleaner)] {
        perCleaner.map { (CleanerID($0.key), $0.value) }
            .sorted { $0.1.freedBytes != $1.1.freedBytes ? $0.1.freedBytes > $1.1.freedBytes : $0.0 < $1.0 }
    }

    enum CodingKeys: String, CodingKey { case version, since, through, freedBytes, cleans, perCleaner, byTrigger }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        since = try? c.decodeIfPresent(Date.self, forKey: .since)
        through = try? c.decodeIfPresent(Date.self, forKey: .through)
        freedBytes = (try? c.decodeIfPresent(Int64.self, forKey: .freedBytes)) ?? 0
        cleans = (try? c.decodeIfPresent(Int.self, forKey: .cleans)) ?? 0
        perCleaner = (try? c.decodeIfPresent([String: PerCleaner].self, forKey: .perCleaner)) ?? [:]
        byTrigger = (try? c.decodeIfPresent([String: Int].self, forKey: .byTrigger)) ?? [:]
    }
}

public protocol TotalsStoring: Sendable {
    /// nil when there is no totals file yet (or it cannot be read).
    func load() -> CleaningTotals?
    func save(_ totals: CleaningTotals)
}

// MARK: - Free space over time (0.6)

/// One reading of free space. `clean` marks the reading taken right after a clean.
public struct FreeSpaceSample: Codable, Equatable, Sendable {
    public var date: Date
    public var freeBytes: Int64
    public var clean: Bool

    public init(date: Date, freeBytes: Int64, clean: Bool = false) {
        self.date = date; self.freeBytes = freeBytes; self.clean = clean
    }

    enum CodingKeys: String, CodingKey { case date = "t", freeBytes = "free", clean = "c" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        freeBytes = try c.decode(Int64.self, forKey: .freeBytes)
        clean = (try? c.decodeIfPresent(Bool.self, forKey: .clean)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(date, forKey: .date)
        try c.encode(freeBytes, forKey: .freeBytes)
        if clean { try c.encode(true, forKey: .clean) }
    }
}

/// How free space is sampled and kept. Pure functions over the samples (oldest first).
public enum TrendRules {
    /// A reading is kept at most once an hour (plus one right after each clean).
    public static let sampleInterval: TimeInterval = 3600
    /// Older readings are dropped.
    public static let keepDays: Double = 90
    /// Readings older than this are thinned to one per `coarseBucket` (the lowest, and marked
    /// when a clean fell in it).
    public static let fineDays: Double = 14
    public static let coarseBucket: TimeInterval = 6 * 3600
    /// What the panel's chart shows.
    public static let chartDays: Double = 56

    /// Whether a reading should be taken now.
    public static func wantsSample(_ samples: [FreeSpaceSample], now: Date) -> Bool {
        guard let last = samples.last else { return true }
        return now.timeIntervalSince(last.date) >= sampleInterval
    }

    /// `samples` plus `sample`, sorted, bounded: readings dated after `sample` (the clock was set back)
    /// are dropped, readings older than `keepDays` go, those older than `fineDays` are thinned.
    public static func appending(_ sample: FreeSpaceSample, to samples: [FreeSpaceSample]) -> [FreeSpaceSample] {
        var out = samples.filter { $0.date <= sample.date }
        out.append(sample)
        return pruned(out, now: sample.date)
    }

    public static func pruned(_ samples: [FreeSpaceSample], now: Date) -> [FreeSpaceSample] {
        let sorted = samples.sorted { $0.date < $1.date }
        let oldest = now.addingTimeInterval(-keepDays * 86_400)
        let fineFrom = now.addingTimeInterval(-fineDays * 86_400)
        var out: [FreeSpaceSample] = []
        var bucket: (key: Int, sample: FreeSpaceSample)? = nil
        for s in sorted where s.date >= oldest {
            if s.date >= fineFrom {
                if let b = bucket { out.append(b.sample); bucket = nil }
                out.append(s)
                continue
            }
            let key = Int(floor(s.date.timeIntervalSinceReferenceDate / coarseBucket))
            if var b = bucket, b.key == key {
                if s.freeBytes < b.sample.freeBytes { b.sample.freeBytes = s.freeBytes; b.sample.date = s.date }
                b.sample.clean = b.sample.clean || s.clean
                bucket = b
            } else {
                if let b = bucket { out.append(b.sample) }
                bucket = (key, s)
            }
        }
        if let b = bucket { out.append(b.sample) }
        return out
    }

    /// The readings of the last `days` days, at most `points` of them (the lowest per slice, a clean
    /// marked when one fell in the slice), for the chart.
    public static func chartPoints(_ samples: [FreeSpaceSample], now: Date, days: Double = chartDays,
                                   points: Int = 112) -> [FreeSpaceSample] {
        let from = now.addingTimeInterval(-days * 86_400)
        let recent = samples.filter { $0.date >= from && $0.date <= now }
        guard recent.count > points, points > 0 else { return recent }
        let slice = days * 86_400 / Double(points)
        var out: [FreeSpaceSample] = []
        var current: (key: Int, sample: FreeSpaceSample)? = nil
        for s in recent {
            let key = min(points - 1, Int(s.date.timeIntervalSince(from) / slice))
            if var c = current, c.key == key {
                if s.freeBytes < c.sample.freeBytes { c.sample.freeBytes = s.freeBytes; c.sample.date = s.date }
                c.sample.clean = c.sample.clean || s.clean
                current = c
            } else {
                if let c = current { out.append(c.sample) }
                current = (key, s)
            }
        }
        if let c = current { out.append(c.sample) }
        return out
    }
}

public protocol TrendStoring: Sendable {
    func load() -> [FreeSpaceSample]
    func save(_ samples: [FreeSpaceSample])
}
