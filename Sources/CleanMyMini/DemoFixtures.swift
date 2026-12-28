import Foundation
import CleanCore

/// `--history-fixture demo` and `--trend-fixture demo` (dry run only): a plausible history and
/// free-space trend, made up but consistent with each other, ending at `now` and at the free space
/// the dry run starts with. About 40 weeks of weekly cleans (around 200 GB in all), one low-space clean
/// after a large download three weeks ago, and a few cleans by hand. Deterministic for a given `now`.
enum DemoFixtures {
    static let gb: Double = 1_073_741_824

    struct Output {
        var history: [RunRecord]       // oldest first
        var trend: [FreeSpaceSample]   // oldest first
    }

    /// What each cleaner's share of a clean is (the rest of the run's freed space is noise).
    /// With Mole on (as in the screenshots) the Xcode and Homebrew piles are Mole's.
    static let shares: [(CleanerID, Double)] = [
        (.powerlog, 0.02), (.appleAI, 0.04), (.xcode, 0), (.homebrew, 0), (.pnpm, 0.15),
        (.orbstack, 0.18), (.docker, 0.08), (.mole, 0.53),
    ]

    static func make(now: Date, endFreeBytes: Int64, weeks: Int = 40, calendar: Calendar = .current) -> Output {
        // First without the download, to learn how much was free three weeks ago; then with a download
        // that leaves 3.8 GB free, which the low-space clean answers.
        let probe = simulate(now: now, weeks: weeks, download: nil, calendar: calendar)
        let shift0 = Double(endFreeBytes) / gb - (probe.samples.last?.1 ?? 0)
        let size = max(0, probe.freeAtDownload + shift0 - 3.8)
        var sim = simulate(now: now, weeks: weeks, download: size, calendar: calendar)
        let shift = Double(endFreeBytes) / gb - (sim.samples.last?.1 ?? 0)
        let history = sim.cleans.map { date, trigger, before, after in
            record(date: date, trigger: trigger, before: (before + shift) * gb, after: (after + shift) * gb, rng: &sim.rng)
        }
        let trend = sim.samples
            .filter { $0.0 >= now.addingTimeInterval(-TrendRules.keepDays * 86_400) }
            .map { FreeSpaceSample(date: $0.0, freeBytes: Int64(max(0.5, $0.1 + shift) * gb), clean: $0.2) }
        return Output(history: history, trend: TrendRules.pruned(trend, now: now))
    }

    struct Simulation {
        var samples: [(Date, Double, Bool)] = []
        var cleans: [(Date, RunTrigger, Double, Double)] = []      // date, trigger, free before, after (GB, relative)
        var freeAtDownload = 0.0
        var rng = SplitMix(seed: 0x6A09E667)
    }

    /// Free space in GB relative to the start, hour by hour: it falls about 0.85 GB a day (builds,
    /// caches, downloads), 85% of it the kind a clean takes back; each Sunday 03:00 a scheduled clean
    /// takes most of that back, and a few cleans happen by hand.
    static func simulate(now: Date, weeks: Int, download: Double?, calendar: Calendar) -> Simulation {
        var sim = Simulation()
        let hour: TimeInterval = 3600
        // On the hour, so the cleans read 03:01 like the schedule's.
        let start = calendar.dateInterval(of: .hour, for: now.addingTimeInterval(-Double(weeks) * 7 * 86_400))?.start
            ?? now.addingTimeInterval(-Double(weeks) * 7 * 86_400)
        let downloadAt = now.addingTimeInterval(-21 * 86_400 - 5 * hour)
        var free = 0.0, pool = 0.0
        var downloaded = false, lowCleaned = false, deleted = false
        var manualDays: Set<Int> = [23, 61, 140, 202]
        var t = start
        while t <= now.addingTimeInterval(-0.5 * hour) {
            let hourOfDay = calendar.component(.hour, from: t)
            let use = 0.85 / 24 * ((9...19).contains(hourOfDay) ? 1.6 : 0.4) * (0.6 + sim.rng.unit() * 0.8)
            free -= use
            pool += use * 0.85
            var trigger: RunTrigger? = nil
            if calendar.component(.weekday, from: t) == 1, hourOfDay == 3 { trigger = .scheduled }
            let day = Int(t.timeIntervalSince(start) / 86_400)
            if manualDays.contains(day), hourOfDay == 15 { trigger = .manual; manualDays.remove(day) }
            if !downloaded, t >= downloadAt {
                downloaded = true
                sim.freeAtDownload = free
                if let download { free -= download }
            } else if downloaded, download != nil, !lowCleaned {
                lowCleaned = true
                trigger = .automatic                                  // the next reading: under 5 GB
            } else if downloaded, let download, !deleted, t >= downloadAt.addingTimeInterval(28 * hour) {
                deleted = true
                free += download - 1                                  // deleted by hand the next day
            }
            sim.samples.append((t, free, false))
            if let trigger {
                let freed = pool * (0.8 + sim.rng.unit() * 0.15)
                let before = free
                free += freed
                pool -= freed
                sim.cleans.append((t.addingTimeInterval(60), trigger, before, free))
                sim.samples.append((t.addingTimeInterval(300), free, true))
            }
            t = t.addingTimeInterval(hour)
        }
        return sim
    }

    static func record(date: Date, trigger: RunTrigger, before: Double, after: Double, rng: inout SplitMix) -> RunRecord {
        let freed = after - before
        // Each step's share, a little different each time; together 97% of the run's gain (the rest
        // is what the disk gained between steps).
        let weights = shares.map { $0.1 * (0.75 + rng.unit() * 0.5) }
        let sum = weights.reduce(0, +)
        var results: [CleanerResult] = []
        for ((c, share), w) in zip(shares, weights) {
            if share == 0 {
                results.append(CleanerResult(cleaner: c, outcome: .skipped("Mole handles this")))
                continue
            }
            let part = freed * 0.97 * w / sum
            results.append(CleanerResult(cleaner: c, outcome: .success, freedBytes: Int64(part), seconds: 4 + rng.unit() * 30,
                                         toolReportedBytes: c == .mole ? Int64(part * 0.9) : nil))
        }
        return RunRecord(date: date, trigger: trigger, freeBytesBefore: Int64(max(0, before)), freeBytesAfter: Int64(max(0, after)),
                         results: results)
    }

    /// A small deterministic generator (SplitMix64).
    struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    }
}
