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
/// `run` never executes anything.
struct DryRunRunner: CleanerRunning {
    let real: CleanerRunning
    let disk: SimulatedDisk?
    /// Latest estimate the interface shows for a cleaner (read on the main actor).
    let currentEstimate: @MainActor @Sendable (CleanerID) -> Int64?

    func estimate(_ cleaner: CleanerID, settings: Settings) async -> Int64? {
        await real.estimate(cleaner, settings: settings)
    }

    func rootDaemonStatus() async -> RootDaemonStatus {
        await real.rootDaemonStatus()
    }

    func run(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerResult {
        let start = Date()
        for line in Self.lines(cleaner, settings: settings) {
            try? await Task.sleep(nanoseconds: 500_000_000)
            onOutput(line)
        }
        if let disk {
            let est = await currentEstimate(cleaner) ?? 0
            disk.add(est > 0 ? est : 1_073_741_824)
        }
        return CleanerResult(cleaner: cleaner, outcome: .success, seconds: Date().timeIntervalSince(start))
    }

    static func lines(_ cleaner: CleanerID, settings: Settings) -> [String] {
        switch cleaner {
        case .powerlog:
            return ["[dry run] root daemon: cleanPowerlog(force: false)",
                    "[dry run] would remove CurrentPowerlog.PLSQL, -wal, -shm",
                    "[dry run] would restart PerfPowerServices",
                    "[dry run] nothing was deleted"]
        case .appleAI:
            var l = ["[dry run] would run clean-appleai.sh --force",
                     "[dry run] would clear Siri and model caches in ~/Library"]
            l.append(settings.appleAIIncludeModelBundles
                     ? "[dry run] root daemon: would remove model bundles under /System/Library/AssetsV2"
                     : "[dry run] model bundles kept (setting off)")
            l.append("[dry run] nothing was deleted")
            return l
        case .pnpm:
            return ["[dry run] would run clean_pnpm.sh --all --yes",
                    "[dry run] would prune the pnpm store",
                    "[dry run] would clear pnpm caches",
                    "[dry run] nothing was deleted"]
        case .orbstack:
            let cmd = settings.orbMode == .prune ? "clean_orb.sh --prune --yes" : "clean_orb.sh --yes"
            return ["[dry run] would run \(cmd)",
                    "[dry run] would remove images and build cache",
                    settings.orbMode == .prune ? "[dry run] volumes and machines kept"
                                               : "[dry run] would remove volumes and machines",
                    "[dry run] nothing was deleted"]
        }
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
