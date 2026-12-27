import Foundation
import CleanCore

/// Disk reader with a mutable free-space figure (dry run + `--simulate-free-gb`).
/// Total bytes come from the real disk.
final class SimulatedDisk: DiskSpaceReading, @unchecked Sendable {
    private let lock = NSLock()
    private var freeBytes: Int64
    private let real: DiskSpaceReading

    init(freeBytes: Int64, real: DiskSpaceReading) {
        self.freeBytes = freeBytes
        self.real = real
    }

    func read() throws -> DiskReading {
        let total = (try? real.read())?.totalBytes ?? max(freeBytes, 1)
        lock.lock(); defer { lock.unlock() }
        return DiskReading(freeBytes: min(freeBytes, total), totalBytes: total)
    }

    func add(_ bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        freeBytes += max(0, bytes)
    }
}

/// Wraps the real runner. `estimate` and `rootDaemonStatus` pass through (both read-only);
/// `run` never executes anything: it prints made-up output that looks like a real run.
struct DryRunRunner: CleanerRunning {
    let real: CleanerRunning
    let disk: SimulatedDisk?
    /// Latest estimate the interface shows for a cleaner (read on the main actor).
    let currentEstimate: @MainActor @Sendable (CleanerID) -> Int64?
    /// `--dry-run-log-lines N`: print N lines per cleaner at `fastRate` lines/s instead of the normal output.
    var fastLines: Int? = nil
    /// `--dry-run-fail`: these cleaners end with a failure.
    var failing: Set<CleanerID> = []

    static let fastRate: Double = 200
    /// Pause between lines of the normal output (20 to 30 lines, so 3 to 4 s per cleaner).
    static let lineDelay: Double = 0.15

    func estimate(_ cleaner: CleanerID, settings: Settings) async -> Int64? {
        await real.estimate(cleaner, settings: settings)
    }

    func rootDaemonStatus() async -> RootDaemonStatus {
        await real.rootDaemonStatus()
    }

    func run(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerResult {
        let start = Date()
        if let n = fastLines {
            // Paced against the clock so the rate holds even when sleeps overshoot.
            let lines = Self.fastLines(cleaner, count: n)
            for (i, line) in lines.enumerated() {
                let due = start.addingTimeInterval(Double(i) / Self.fastRate)
                let wait = due.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                onOutput(line)
            }
        } else {
            for line in Self.lines(cleaner, settings: settings) {
                try? await Task.sleep(nanoseconds: UInt64(Self.lineDelay * 1e9))
                onOutput(line)
            }
        }
        if failing.contains(cleaner) {
            onOutput("[dry run] pretending this step failed (--dry-run-fail)")
            return CleanerResult(cleaner: cleaner, outcome: .failed(Self.failureReason(cleaner)),
                                 seconds: Date().timeIntervalSince(start))
        }
        if let disk {
            let est = await currentEstimate(cleaner) ?? 0
            disk.add(est > 0 ? est : 1_073_741_824)
        }
        return CleanerResult(cleaner: cleaner, outcome: .success, seconds: Date().timeIntervalSince(start))
    }

    static func failureReason(_ cleaner: CleanerID) -> String {
        switch cleaner {
        case .appleAI:
            "model bundles: 2 could not be removed (operation not permitted) in /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels/purpose_auto; the root daemon ended with exit code 1 (dry run, nothing was deleted)"
        case .powerlog: "root daemon unreachable (dry run)"
        case .pnpm: "clean_pnpm.sh exited with code 1 (dry run)"
        case .orbstack: "clean_orb.sh exited with code 2: orbctl did not stop in time (dry run)"
        }
    }

    /// `count` numbered lines, every seventh one long enough to wrap.
    static func fastLines(_ cleaner: CleanerID, count: Int) -> [String] {
        (1...max(1, count)).map { i in
            if i % 7 == 0 {
                return "[dry run] \(cleaner.rawValue) line \(i) of \(count): would remove /Users/me/Library/Caches/\(cleaner.rawValue)/store/v10/files/\(String(format: "%02x", i % 256))/\(String(repeating: "abcdef0123456789", count: 5)) (\(i % 900 + 12) KB)"
            }
            return "[dry run] \(cleaner.rawValue) line \(i) of \(count)"
        }
    }

    /// About thirty lines per cleaner, shaped like the real scripts' output.
    static func lines(_ cleaner: CleanerID, settings: Settings) -> [String] {
        var l: [String] = []
        switch cleaner {
        case .powerlog:
            l = ["==> Power log (root daemon: cleanPowerlog, force: false)",
                 "[dry run] database: /private/var/db/powerlog/Library/BatteryLife/CurrentPowerlog.PLSQL",
                 "[dry run] size: 1.9 GB (threshold 1 GB)"]
            for (i, table) in ["PLBatteryAgent_EventBackward_Battery", "PLDisplayAgent_EventForward_Display",
                               "PLProcessMonitorAgent_EventInterval_ProcessMonitorInterval", "PLCoalitionAgent_EventInterval_CoalitionInterval",
                               "PLApplicationAgent_EventForward_Application", "PLScreenStateAgent_EventForward_ScreenState",
                               "PLSpringBoardAgent_Aggregate_SBNotifications_Aggregate", "PLXPCAgent_EventPoint_MetricMonitorInstantKeys"].enumerated() {
                l.append("[dry run] table \(table): \(120_000 + i * 31_337) rows")
            }
            l += ["[dry run] would remove CurrentPowerlog.PLSQL",
                  "[dry run] would remove CurrentPowerlog.PLSQL-wal (212 MB)",
                  "[dry run] would remove CurrentPowerlog.PLSQL-shm (32 KB)",
                  "[dry run] would restart PerfPowerServices (launchctl kickstart -k system/com.apple.PerfPowerServices)",
                  "[dry run] would check for processes holding the deleted database (lsof +L1)"]
        case .appleAI:
            l = ["==> clean-appleai.sh --force",
                 "[dry run] Siri and model caches in ~/Library"]
            for dir in ["Caches/com.apple.siri.inference", "Caches/com.apple.siri.embeddings", "Caches/com.apple.e5rt.e5bundlecache",
                        "Caches/com.apple.mediaanalysisd", "Caches/com.apple.naturallanguaged", "Biome/streams/restricted/Siri.Remembers",
                        "Caches/com.apple.intelligenceplatform", "Caches/com.apple.generativeexperiences"] {
                l.append("[dry run] would remove ~/Library/\(dir)")
            }
            if settings.appleAIIncludeModelBundles {
                l.append("==> Removing system model bundles (root daemon)")
                l.append("[dry run] System model bundles (6)")
                for (i, g) in ["UAF_FM_GenerativeModels", "UAF_Siri_Understanding", "UAF_IF_Planner", "UAF_Photos_MagicCleanup",
                               "UAF_SummarizationKitConfiguration", "UAF_TKModelMessages"].enumerated() {
                    l.append("[dry run]   \(String(format: "%.1f", Double(i + 1) * 61.7)) MB\t/System/Library/AssetsV2/com_apple_MobileAsset_\(g)/purpose_auto/\(String(repeating: "0f3a9c", count: 6)).asset")
                }
                l.append("[dry run] Left alone, protected by macOS (2): secure model images mounted read-only by macOS")
                l.append("[dry run] Removed 6 bundles (1.3 GB). 2 left alone: protected by macOS (secure model images that macOS keeps mounted read-only).")
            } else {
                l.append("[dry run] model bundles kept (setting off)")
            }
        case .pnpm:
            l = ["==> clean_pnpm.sh --all --yes",
                 "[dry run] pnpm store path: /Users/me/Library/pnpm/store/v10",
                 "[dry run] pnpm cache path: /Users/me/Library/Caches/pnpm"]
            for (i, pkg) in ["typescript@5.7.2", "esbuild@0.24.0", "@swc/core@1.9.3", "vite@6.0.5", "react-dom@19.0.0",
                             "next@15.1.2", "eslint@9.17.0", "@types/node@22.10.2", "prettier@3.4.2", "vitest@2.1.8",
                             "rollup@4.29.1", "@babel/core@7.26.0"].enumerated() {
                l.append("[dry run] would remove \(pkg) (\((i * 37) % 90 + 4) MB)")
            }
            l += ["[dry run] would prune the pnpm store (18,214 files, 1,203 packages)",
                  "[dry run] would clear the metadata cache"]
        case .orbstack:
            let cmd = settings.orbMode == .prune ? "clean_orb.sh --prune --yes" : "clean_orb.sh --yes"
            l = ["==> \(cmd)", "[dry run] OrbStack is stopped; would start it"]
            for (i, image) in ["postgres:17", "redis:7.4", "node:22-bookworm", "python:3.13-slim", "nginx:1.27",
                               "ghcr.io/example/api:latest", "mcr.microsoft.com/devcontainers/base:ubuntu"].enumerated() {
                l.append("[dry run] would remove image \(image) (\(200 + i * 113) MB)")
            }
            l += ["[dry run] would remove build cache (2.4 GB)",
                  settings.orbMode == .prune ? "[dry run] volumes and machines kept" : "[dry run] would remove volumes and machines",
                  "[dry run] would stop OrbStack again"]
        }
        l.append("[dry run] nothing was deleted")
        return l
    }
}

/// Reports the given cleaners as busy (dry run + `--probe-busy`).
struct FakeBusyProbe: ActivityProbing {
    let busy: Set<CleanerID>

    func probe() async -> ActivityReport {
        var r = ActivityReport()
        r.busy = busy
        r.agentSessions = ["Claude Code"]
        r.secondsSinceUserInput = 12
        if busy.contains(.orbstack) {
            r.orbStackRunning = true
            r.runningContainers = 2
            r.dockerCommands = [ProcessSummary(pid: 99901, command: "docker compose up", startedBy: "Claude Code")]
            r.reasons[.orbstack] = "Dry run: 2 containers are running, started by Claude Code"
        }
        if busy.contains(.pnpm) {
            r.pnpmInstalls = [ProcessSummary(pid: 99902, command: "pnpm install", startedBy: "Claude Code")]
            r.reasons[.pnpm] = "Dry run: pnpm install is running, started by Claude Code"
        }
        for c in busy where r.reasons[c] == nil {
            r.reasons[c] = "Dry run: pretending \(c.title) is in use"
        }
        return r
    }
}

/// Sleeps a fixed interval whatever the coordinator asks for (dry run + `--tick-seconds`).
struct FixedTickClock: CleanCore.Clock {
    let seconds: Double
    func now() -> Date { Date() }
    func sleep(seconds _: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
