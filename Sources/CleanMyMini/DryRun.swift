import Foundation
import CleanCore
import CleanRunner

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
    /// `--dry-run-unavailable mole`: these cleaners report "not installed".
    var unavailable: Set<CleanerID> = []
    /// `--dry-run-hold`: this cleaner stops for `holdSeconds` after its first line (screenshots).
    var hold: CleanerID? = nil
    static let holdSeconds: Double = 60
    /// `--simulate-estimates`: fixed estimates (bytes) for these cleaners.
    var estimates: [CleanerID: Int64] = [:]
    /// `--preview-real systemLeftovers`: that cleaner's Preview is the real, read-only listing
    /// (`ScriptRunner.preview` → `UserTempSweep.scan` and the helper's dryRun; never `remove`).
    var realPreview: Set<CleanerID> = []
    /// `--detect`: detection is faked, so the real runner is not asked whether Mole is installed.
    var fakeDetection = false
    /// Whether Mole counts as installed in this dry run (it takes the piles it also removes).
    var moleInstalled = true

    func leftToMole(_ cleaner: CleanerID, _ settings: Settings) -> Bool {
        cleaner != .mole && CleanerRegistry.entirelyLeftToMole(cleaner, settings: settings, moleInstalled: moleInstalled)
    }

    static let fastRate: Double = 200
    /// Pause between lines of the normal output (20 to 30 lines, so 3 to 4 s per cleaner).
    static let lineDelay: Double = 0.15

    /// Mole's dry-run figure in the canned output below (783.1MB, decimal).
    static let moleCannedBytes: Int64 = 783_100_000
    /// What the canned run says it removed: less than the preview, as a real run may (the app's
    /// own figure is the simulated free-space gain, so the log window shows both).
    static let moleCannedRemovedBytes: Int64 = 702_400_000

    /// Canned figure of a custom folder cleaner without `--simulate-estimates`.
    static let customCannedBytes: Int64 = 640_000_000

    func estimate(_ cleaner: CleanerID, settings: Settings) async -> Int64? {
        if unavailable.contains(cleaner) { return nil }
        if leftToMole(cleaner, settings) { return 0 }
        if let fixed = estimates[cleaner] { return fixed }
        // The user's own cleaners are never measured in a dry run (a command cannot be at all).
        if let custom = settings.custom(cleaner) { return custom.kind == .emptyFolder ? Self.customCannedBytes : nil }
        // The real Mole estimate edits Mole's whitelist for a moment (Trash protection); a dry run
        // never touches it, so it shows the canned figure.
        if cleaner == .mole { return Self.moleCannedBytes }
        return await real.estimate(cleaner, settings: settings)
    }

    func availability(_ cleaner: CleanerID) async -> String? {
        if unavailable.contains(cleaner) { return cleaner == .mole ? "Mole is not installed" : "\(cleaner.title) is not available" }
        if fakeDetection { return nil }        // the fake detection decides (Coordinator.refreshAvailability)
        return await real.availability(cleaner)
    }

    func rootDaemonStatus() async -> RootDaemonStatus {
        await real.rootDaemonStatus()
    }

    func run(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerResult {
        let start = Date()
        if leftToMole(cleaner, settings) {
            onOutput(ScriptRunner.moleHandlesLineForDryRun(cleaner, settings: settings))
            return CleanerResult(cleaner: cleaner, outcome: .skipped(ScriptRunner.moleHandlesThis), seconds: Date().timeIntervalSince(start))
        }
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
            var lines = settings.custom(cleaner).map(Self.customRunLines) ?? Self.lines(cleaner, settings: settings)
            if let line = ScriptRunner.handOverLine(cleaner, settings: settings, moleActive: moleInstalled && settings.enabledCleaners.contains(.mole)) {
                lines.insert(line, at: 0)
            }
            for (i, line) in lines.enumerated() {
                try? await Task.sleep(nanoseconds: UInt64(Self.lineDelay * 1e9))
                onOutput(line)
                if i == 0, hold == cleaner { try? await Task.sleep(nanoseconds: UInt64(Self.holdSeconds * 1e9)) }
            }
        }
        if failing.contains(cleaner) {
            onOutput("[dry run] pretending this step failed (--dry-run-fail)")
            return CleanerResult(cleaner: cleaner, outcome: .failed(Self.failureReason(cleaner)),
                                 seconds: Date().timeIntervalSince(start))
        }
        if let disk {
            let est = await currentEstimate(cleaner) ?? 0
            disk.add(est > 0 ? est : ByteSize.bytes(gigabytes: 1))
        }
        return CleanerResult(cleaner: cleaner, outcome: .success, seconds: Date().timeIntervalSince(start),
                             toolReportedBytes: cleaner == .mole ? Self.moleCannedRemovedBytes : nil)
    }

    // MARK: Preview (the user-facing "what would be removed", canned in dry run)

    /// Canned figures when `--simulate-estimates` gives none (bytes).
    static let previewCannedBytes: [CleanerID: Int64] = [
        .powerlog: 2_040_109_465, .appleAI: 4_939_212_390, .pnpm: 3_758_096_384, .orbstack: 7_194_070_221, .mole: moleCannedBytes,
        .xcode: 9_448_928_051, .homebrew: 1_288_490_188, .docker: 4_724_464_025, .trash: 1_503_238_553,
        .systemLeftovers: 4_210_000_000,
    ]

    /// The preview never touches the system in dry run: canned listings shaped like the real ones,
    /// one line every `lineDelay`, with the `--simulate-estimates` figure (or a canned one).
    func preview(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        let start = Date()
        if leftToMole(cleaner, settings) {
            onOutput(ScriptRunner.moleHandlesLineForDryRun(cleaner, settings: settings))
            return PreviewResult(cleaner: cleaner, outcome: .success, bytes: 0, seconds: Date().timeIntervalSince(start), leftToMole: true)
        }
        if realPreview.contains(cleaner) {
            onOutput("[dry run] real read-only listing (--preview-real)")
            return await real.preview(cleaner, settings: settings, onOutput: onOutput)
        }
        let custom = settings.custom(cleaner)
        let bytes = estimates[cleaner] ?? Self.previewCannedBytes[cleaner] ?? (custom != nil ? Self.customCannedBytes : 0)
        let bound: PreviewBound = cleaner == .mole ? .atLeast : .about
        var lines = custom.map { Self.customPreviewLines($0, bytes: bytes) } ?? Self.previewLines(cleaner, settings: settings, bytes: bytes)
        if let line = ScriptRunner.handOverLine(cleaner, settings: settings, moleActive: moleInstalled && settings.enabledCleaners.contains(.mole)) {
            lines.insert(line, at: 0)
        }
        for (i, line) in lines.enumerated() {
            try? await Task.sleep(nanoseconds: UInt64(Self.lineDelay * 1e9))
            onOutput(line)
            if i == 0, hold == cleaner { try? await Task.sleep(nanoseconds: UInt64(Self.holdSeconds * 1e9)) }
        }
        if failing.contains(cleaner) {
            onOutput("[dry run] pretending this preview failed (--dry-run-fail)")
            return PreviewResult(cleaner: cleaner, outcome: .failed(Self.failureReason(cleaner)), bytes: nil,
                                 seconds: Date().timeIntervalSince(start))
        }
        if custom?.kind == .command {
            return PreviewResult(cleaner: cleaner, outcome: .success, bytes: nil, seconds: Date().timeIntervalSince(start))
        }
        return PreviewResult(cleaner: cleaner, outcome: .success, bytes: bytes, bound: bound,
                             seconds: Date().timeIntervalSince(start))
    }

    /// A custom cleaner's preview, canned: nothing on the Mac is read and no command runs.
    static func customPreviewLines(_ c: CustomCleaner, bytes: Int64) -> [String] {
        switch c.kind {
        case .emptyFolder:
            return ["==> \(c.name): empty \(c.folder); runs in CleanMyMini, as you [dry run: canned]",
                    "Would remove 3 items, largest first:",
                    "     \(size(bytes * 6 / 10))  changed 2026-09-14  modules-2",
                    "     \(size(bytes * 3 / 10))  changed 2026-10-02  transforms-4",
                    "     \(size(bytes / 10))  changed 2026-11-20  jars-9",
                    "Kept: 2 items (48 MB).",
                    "The folder itself stays. Links are removed as links, never followed.",
                    "Would free: about \(size(bytes)) (\(bytes / 1024) KB)"]
        case .command:
            return ["==> \(c.name): a command you added [dry run: canned]", "$ \(c.command)",
                    "A command cannot be previewed: CleanMyMini cannot know what it would remove, so this is not a safe preview.",
                    "Would free: unknown"]
        }
    }

    /// "3.5 GB" for canned lines.
    static func size(_ bytes: Int64) -> String {
        let b = Double(bytes)
        return b >= ByteSize.gb ? String(format: "%.1f GB", b / ByteSize.gb) : String(format: "%.0f MB", b / ByteSize.mb)
    }

    static func previewLines(_ cleaner: CleanerID, settings: Settings, bytes: Int64) -> [String] {
        let kb = bytes / 1024
        switch cleaner {
        case .powerlog:
            return ["==> Power log (root helper, size only) [dry run: canned]",
                    "powerlog total: \(size(bytes + 104_857_600))",
                    "DB size: \(size(bytes - 220_200_960))  (/private/var/db/powerlog/Library/PerfPowerTelemetry/BackgroundProcessing/CurrentBackgroundProcessingDB.BGSQL)",
                    "A clean would remove the database and its WAL/SHM files, then restart PerfPowerServices."]
        case .appleAI:
            var l = ["==> clean-appleai.sh --dry-run --user-only [dry run: canned]",
                     "User history and caches (6)"]
            for (size, dir) in [("412M", "Caches/com.apple.siri.embeddings"), ("188M", "Caches/com.apple.siri.inference"),
                                ("96M", "Biome/streams/restricted/Siri.Remembers"), ("41M", "Caches/com.apple.assistantd"),
                                ("12M", "Logs/com.apple.siri"), ("2.1M", "Biome/databases/IntelligenceFlow.db")] {
                l.append("\(size)\t/Users/me/Library/\(dir)")
            }
            l += ["751M\ttotal", "Preview only. Use --force for user data or --force --assets for both."]
            if settings.appleAIIncludeModelBundles {
                l += ["", "==> System model bundles (root helper, size only)"]
                for g in ["UAF_FM_GenerativeModels", "UAF_Siri_Understanding", "UAF_IF_Planner", "UAF_SummarizationKitConfiguration"] {
                    l.append("would remove /System/Library/AssetsV2/com_apple_MobileAsset_\(g)/purpose_auto/\(String(repeating: "0f3a9c", count: 4)).asset")
                }
                l.append("Model bundles a clean would remove: \(size(bytes - 787_480_576))")
            } else {
                l.append("System model bundles are kept: their setting is off (Settings › Apple AI Data).")
            }
            return l
        case .pnpm:
            return ["==> clean_pnpm.sh --all --dry-run [dry run: canned]",
                    "pnpm store: /Users/me/Library/pnpm/store/v10", "  \(size(bytes - 251_658_240)) on disk",
                    "        \(size(bytes - 461_373_440))  files", "      200 MB  index",
                    "pnpm cache: /Users/me/Library/Caches/pnpm", "  240 MB on disk",
                    "      198 MB  metadata-v1.3", "       42 MB  dlx", "",
                    "A clean would run:", "  pnpm store prune        (packages no project uses)",
                    "  pnpm cache delete '*'   (registry metadata)", "  rm -rf /Users/me/Library/Caches/pnpm",
                    "  rm -rf /Users/me/Library/pnpm/store/v10",
                    "Packages are downloaded again by the next pnpm install. Files still linked into a",
                    "project's node_modules keep their space, so the disk can gain less than this.",
                    "Would free: about \(size(bytes)) (\(kb) KB)"]
        case .orbstack:
            let prune = settings.orbMode == .prune
            var l = ["==> clean_orb.sh \(prune ? "--prune " : "")--dry-run [dry run: canned]",
                     "Preview: nothing is deleted, and OrbStack is not started, stopped or quit.",
                     "OrbStack is running.", "",
                     "OrbStack's files:",
                     "    \(size(bytes + 4_617_089_843))  /Users/me/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data",
                     "      18 MB  /Users/me/.orbstack/log", "",
                     "Docker data (docker system df):",
                     "  TYPE            TOTAL       SIZE  RECLAIMABLE",
                     "  Images             14     8.41GB  5.62GB (66%)",
                     "  Containers          5     212MB   96.4MB (45%)",
                     "  Local Volumes       3     3.1GB   0B (0%)",
                     "  Build Cache        61     1.53GB  1.53GB", ""]
            if prune {
                l += ["Mode: prune. Volumes, Kubernetes data and Linux machines are kept.",
                      "A clean would run: docker system prune -af, then docker builder prune -af",
                      "(unused images, stopped containers, unused networks, build cache).",
                      "OrbStack's disk image can take a while to give the space back to macOS."]
            } else {
                l += ["Mode: full reset. All containers, images, build cache, volumes, Kubernetes data",
                      "and Linux machines are deleted; OrbStack's settings are kept.",
                      "A clean would quit OrbStack, run orbctl reset --yes, then remove the files above."]
            }
            l.append("Would free: about \(size(bytes)) (\(kb) KB)")
            return l
        case .mole:
            return ["==> /opt/homebrew/bin/mo clean --dry-run (Mole 1.78.0) [dry run: canned output]",
                    settings.moleLeaveTrash ? "The Trash is left alone, as in a clean (Settings › Mole)."
                                            : "Leave the Trash alone is off in Settings: a clean empties the Trash."]
                + moleCannedLines
                + ["Mole's preview leaves out the npm, pnpm, pip and Docker caches a clean also clears, so a clean usually frees more."]
        case .xcode:
            return ["==> clean_xcode.sh --dry-run [dry run: canned]", "Xcode: /Users/me/Library/Developer",
                    "Derived data: \(size(bytes / 2))  (~/Library/Developer/Xcode/DerivedData)",
                    "Unavailable simulators: 3, 2.2 GB",
                    "    iPhone 15 Pro (6A1F0C2E-1B7D-4C55-9E21-3F0B8E1C2D44) (Shutdown) (unavailable, runtime profile not found)",
                    "Old device support: 1.9 GB (keeps the 2 newest OS versions and any used in the last 90 days)",
                    "      1.9 GB  iOS DeviceSupport/iPhone15,2 17.4 (21E219)",
                    "Simulator caches: 640.0 MB  (~/Library/Developer/CoreSimulator/Caches)",
                    "Archives are never touched.", "",
                    "A clean would run:", "  rm -rf ~/Library/Developer/Xcode/DerivedData/*", "  xcrun simctl delete unavailable",
                    "  rm -rf <the old device support folders above>", "  rm -rf ~/Library/Developer/CoreSimulator/Caches/*",
                    "Would free: about \(size(bytes)) (\(kb) KB)"]
        case .homebrew:
            return ["==> clean_brew.sh --dry-run [dry run: canned]", "Homebrew: /opt/homebrew/bin/brew (cache /Users/me/Library/Caches/Homebrew)",
                    "  Would remove: /opt/homebrew/Cellar/python@3.13/3.13.9 (3,612 files, 66.0MB)",
                    "  Would remove: /opt/homebrew/Cellar/node/25.1.0 (2,014 files, 81.2MB)",
                    "  Would remove: /Users/me/Library/Caches/Homebrew/downloads/0b1f…--ffmpeg--8.0.arm64_tahoe.bottle.tar.gz (24.9MB)", "",
                    "A clean would run: brew cleanup --prune=all", "Would free: about \(size(bytes)) (\(kb) KB)"]
        case .docker:
            return ["==> clean_docker.sh --dry-run [dry run: canned]",
                    "Preview: nothing is deleted, and Docker Desktop is not started, stopped or quit.", "Docker Desktop is running.", "",
                    "Docker data (docker system df):", "  TYPE            TOTAL       SIZE  RECLAIMABLE",
                    "  Images              9      5.4GB  3.1GB (57%)", "  Containers          2      12MB   0B (0%)",
                    "  Local Volumes       3      810MB  0B (0%)", "  Build Cache        41      1.6GB  1.6GB", "",
                    "Volumes are kept.", "A clean would remove unused images, stopped containers and unused networks.",
                    "A clean would remove the build cache (docker builder prune -af).",
                    "Would free: about \(size(bytes)) (\(kb) KB)"]
        case .trash:
            return ["==> Trash: items trashed more than \(settings.trashMinAgeDays) days ago (~/.Trash) [dry run: canned]",
                    "Would remove 12 items, oldest first:",
                    "     1.1 GB  trashed 2026-10-02  Old project.zip", "   220.4 MB  trashed 2026-11-14  Screen Recording.mov",
                    "Kept: 4 newer items (310 MB).", "Would free: about \(size(bytes)) (\(kb) KB)"]
        case .systemLeftovers:
            let days = settings.systemLeftoversStaleDays
            return ["==> System leftovers: items neither changed nor created in the last \(days == 1 ? "1 day" : "\(days) days") (list only) [dry run: canned]",
                    "Finder’s temporary copies: 3 items, \(size(bytes * 7 / 10)); kept 2: 1 in use, 1 not stale yet.",
                    "     2.9 GB  NSIRD_Finder_4kQmZt", "   640.0 MB  NSIRD_Finder_b81TfQ", "    88.0 MB  NSIRD_screencaptureui_Xc2p1a",
                    "Your temporary folder: 14 items, \(size(bytes * 2 / 10)); kept 31: 12 in use, 8 belongs to a running app, 6 lock file or socket, 5 not stale yet.",
                    "   410.0 MB  playwright-transform-cache-501", "   120.0 MB  three-paths-8C8AWy",
                    "Deleted simulators’ temporary folders: 2 items, 24 MB.",
                    "System folders (root helper, list only):",
                    "  Diagnostic reports (/Library/Logs/DiagnosticReports): 38 files, 52 MB; 9 not stale yet.",
                    "  System logs (/private/var/log): 11 files, 18 MB; 4 not stale yet.",
                    "  Temporary system cache files (/Library/Caches): 0 files, 0 MB.",
                    "  Core dumps (/cores): not on this Mac.",
                    "Would free: about \(size(bytes)) (\(kb) KB)"]
        default:
            return ["[dry run] no canned listing for \(cleaner.rawValue)", "Would free: about 0 MB (0 KB)"]
        }
    }

    static func failureReason(_ cleaner: CleanerID) -> String {
        switch cleaner {
        case .appleAI:
    "model bundles: 2 could not be removed (operation not permitted) in /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels/purpose_auto; the root daemon ended with exit code 1 (dry run, nothing was deleted)"
        case .powerlog: "root daemon unreachable (dry run)"
        case .pnpm: "clean_pnpm.sh exited with code 1 (dry run)"
        case .orbstack: "clean_orb.sh exited with code 2: orbctl did not stop in time (dry run)"
        case .mole: "exit code 1: Cannot read your whitelist: /Users/me/.config/mole/whitelist (dry run)"
        case .xcode: "clean_xcode.sh exited with code 1: 'simctl delete unavailable' failed (dry run)"
        case .homebrew: "clean_brew.sh exited with code 1: Another brew command is running (dry run)"
        case .docker: "clean_docker.sh exited with code 1: 'docker builder prune' failed (dry run)"
        case .trash: "1 item could not be removed (dry run)"
        default: "failed (dry run)"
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

    /// A custom cleaner's run, canned (nothing is removed, no command runs).
    static func customRunLines(_ c: CustomCleaner) -> [String] {
        switch c.kind {
        case .emptyFolder:
            return ["==> \(c.name): empty \(c.folder); runs in CleanMyMini, as you",
                    "[dry run] would remove modules-2", "[dry run] would remove transforms-4", "[dry run] would remove jars-9",
                    "[dry run] 2 items kept", "[dry run] nothing was deleted"]
        case .command:
            return ["==> \(c.name): your command, run as you with /bin/zsh -f -c from your home folder", "$ \(c.command)",
                    "[dry run] the command was not run"]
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
        case .mole:
            // Lines of a real `mo clean --dry-run` without a TTY (Mole 1.78.0), home folder renamed.
            l = ["==> /opt/homebrew/bin/mo clean (Mole 1.78.0) [dry run: canned output]",
                 settings.moleLeaveTrash
                    ? "Trash left alone: /Users/me/.Trash is added to /Users/me/.config/mole/whitelist for this run."
                    : "Leave the Trash alone is off in Settings: Mole empties the Trash."]
            l += moleCannedLines
            l.append("Removed: 702.4MB · 151 items   [dry run: canned]")
            l.append("Mole reports 702.4MB removed (151 items).")
        case .xcode:
            l = ["==> clean_xcode.sh --yes", "[dry run] would remove ~/Library/Developer/Xcode/DerivedData/* (4 projects)",
                 "[dry run] would run xcrun simctl delete unavailable (3 simulators)",
                 "[dry run] would remove iOS DeviceSupport/iPhone15,2 17.4 (21E219)",
                 "[dry run] would remove ~/Library/Developer/CoreSimulator/Caches/*", "[dry run] Archives are never touched"]
        case .homebrew:
            l = ["==> clean_brew.sh --yes", "==> brew cleanup --prune=all",
                 "[dry run] would remove /opt/homebrew/Cellar/python@3.13/3.13.9 (3,612 files, 66.0MB)",
                 "[dry run] would remove /opt/homebrew/Cellar/node/25.1.0 (2,014 files, 81.2MB)",
                 "[dry run] would remove 14 cached downloads"]
        case .docker:
            l = ["==> clean_docker.sh --yes", "==> docker system prune -af (unused images, stopped containers, unused networks, build cache)",
                 "[dry run] would remove 6 images (3.1 GB)", "==> docker builder prune -af", "[dry run] would remove build cache (1.6 GB)",
                 "Volumes were kept."]
        case .systemLeftovers:
            l = ["==> System leftovers: removing stale items",
                 "[dry run] Finder’s temporary copies: would remove 3 items (3.6 GB); 1 in use, kept",
                 "[dry run] Your temporary folder: would remove 14 items (530 MB); 12 in use, 6 lock file or socket, kept",
                 "[dry run] System folders: would remove 49 files (70 MB)"]
        case .trash:
            l = ["==> Trash: removing items trashed more than \(settings.trashMinAgeDays) days ago",
                 "[dry run] would remove Old project.zip (1.1 GB)", "[dry run] would remove Screen Recording.mov (220 MB)",
                 "[dry run] 4 newer items kept"]
        default:
            l = ["[dry run] \(cleaner.rawValue): nothing to do"]
        }
        l.append("[dry run] nothing was deleted")
        return l
    }
}

/// Output of a real `mo clean --dry-run` (scratch capture, rulers and blank lines dropped).
let moleCannedLines: [String] = [
    "Clean Your Mac",
    "Dry Run Mode, Preview only, no deletions",
    "◎ System caches need sudo, run sudo -v && mo clean --dry-run for full preview",
    "⚙ Apple Silicon | Free space: 52.20GB",
    "⚙ Whitelist: 29 core patterns active",
    "➤ User essentials",
    "  ○ User app cache · 11 items, 53.0MB dry",
    "  ○ User app logs · 9 items, 119KB dry",
    "➤ App caches",
    "  ○ Crash reporter data · 3 items, 12KB dry",
    "  ○ Geod temp files · 3 items, 672KB dry",
    "  ○ macOS Help system cache · 5 items, 42.1MB dry",
    "  ○ Maps geo tile cache · 5 items, 52.8MB dry",
    "  ○ Apple Media Services cache · 5 items, 3.4MB dry",
    "  ○ Handoff clipboard cache · 0B dry",
    "➤ Browsers",
    "  ○ GoogleUpdater CRX cache · 4KB dry",
    "  ○ GoogleUpdater old files · 1.1MB dry",
    "  ○ Firefox cache · 44.3MB dry",
    "➤ Cloud & Office",
    "  ✓ Nothing to clean",
    "➤ Developer tools",
    "  ○ npm cache · would clean",
    "  ○ npm logs · 3 items, 12KB dry",
    "  ○ pnpm cache · would clean",
    "  ○ pip cache · would clean",
    "  ○ uv cache · 8 items, 620.1MB dry",
    "  ○ Docker build cache and dangling images · would prune, build cache unused for 7 days",
    "  ⊙ OrbStack container data · 2.55GB",
    "  ○ GitHub CLI cache · would clean",
    "  ○ Google Cloud logs · 8KB dry",
    "  ○ Python bytecode cache · google-cloud-sdk · 107 dirs, 18.3MB dry",
    "  ○ Sentry crash reports · 4KB dry",
    "➤ Apps & utilities",
    "  ○ Zsh completion cache · 53KB dry",
    "➤ Virtualization",
    "  ✓ Nothing to clean",
    "➤ Application Support",
    "  ✓ Nothing to clean",
    "➤ App leftovers",
    "  ✓ Nothing to clean",
    "➤ Apple Silicon updates",
    "  ✓ Nothing to clean",
    "➤ Device backups & firmware",
    "  ✓ Nothing to clean",
    "➤ Time Machine",
    "  ✓ Nothing to clean",
    "➤ Large files",
    "  ⊙ Docker storage · Images 80.91MB, 80.91MB reclaimable · Build cache 3.521GB, 3.202GB reclaimable",
    "  ⊙ OrbStack data · 2.55GB · ~/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data",
    "  ⊙ Hugging Face cache · 1.62GB · ~/.cache/huggingface",
    "  Kept for you to review · mo analyze <path>",
    "➤ Project artifacts",
    "  ✓ Nothing to clean",
    "Dry run complete - no changes made",
    "Potential space: 783.1MB · 160 items",
    "Detailed file list: /Users/me/.config/mole/clean-list.txt",
    "Skipped in this preview · Chrome, Clang, Claude, Codex, Xcode"
]

/// Reports the given cleaners as busy (dry run + `--probe-busy`), worded as the real probe words
/// them (`ActivityClassifier`), so the prompt looks as it would (screenshots).
struct FakeBusyProbe: ActivityProbing {
    let busy: Set<CleanerID>
    /// `--probe-processes`: process names reported as running.
    var processNames: Set<String> = []

    func probe() async -> ActivityReport {
        var r = ActivityReport()
        r.busy = busy
        r.processNames = processNames
        // The user's own cleaners' busy rule, by process name, worded as the real probe words it.
        for d in CleanerRegistry.custom where !d.busyProcessNames.isEmpty {
            if let name = d.busyProcessNames.first(where: { n in processNames.contains { $0.lowercased() == n.lowercased() } }) {
                r.busy.insert(d.id)
                r.reasons[d.id] = "\(name) is running."
            }
        }
        r.agentSessions = ["Claude Code"]
        r.secondsSinceUserInput = 12
        if busy.contains(.orbstack) {
            r.orbStackRunning = true
            r.runningContainers = 2
            r.dockerCommands = [ProcessSummary(pid: 99901, command: "docker compose up", startedBy: "Claude Code")]
            r.reasons[.orbstack] = "2 containers are running, started by Claude Code."
        }
        if busy.contains(.mole) {
            r.reasons[.mole] = "xcodebuild is running, started by Claude Code."
        }
        if busy.contains(.pnpm) {
            r.pnpmInstalls = [ProcessSummary(pid: 99902, command: "pnpm install", startedBy: "Claude Code")]
            r.reasons[.pnpm] = "pnpm install is running, started by Claude Code."
        }
        for c in busy where r.reasons[c] == nil {
            r.reasons[c] = "Dry run: pretending \(c.title) is in use"
        }
        return r
    }
}

/// Sleeps a fixed interval whatever the coordinator asks for (dry run + `--tick-seconds`), and with
/// `--now` reads a clock that started at that moment and runs on in real time.
struct FixedTickClock: CleanCore.Clock {
    /// nil: sleep as long as the coordinator asks (only `--now` given).
    let seconds: Double?
    /// Added to the real time (`--now`).
    var offset: TimeInterval = 0
    func now() -> Date { Date().addingTimeInterval(offset) }
    func sleep(seconds asked: Double) async {
        try? await Task.sleep(nanoseconds: UInt64((seconds ?? asked) * 1_000_000_000))
    }
}


/// `--detect xcode,homebrew|none|all`: detection that finds exactly these tools, at their usual
/// places (nothing on the Mac is looked at).
struct FakeDetector: ToolDetecting {
    let tools: [DevTool]

    func detect() async -> Detected {
        Detected(tools: Dictionary(uniqueKeysWithValues: tools.map { tool in
            let recipe = ToolDetector.recipe(tool)
            return (tool, DetectedTool(tool: tool, app: recipe.appPaths.first,
                                       executable: recipe.appPaths.isEmpty ? recipe.executables.first : nil))
        }))
    }
}
