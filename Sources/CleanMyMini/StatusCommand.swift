import Foundation
import CleanCore
import CleanEngine
import CleanRunner
import CleanRootProtocol
import CleanUI

/// `CleanMyMini --print-status`: prints a read-only report and exits, before any interface,
/// status item or engine exists. It reads settings, history and the disk, runs the permission
/// checks (which never prompt or register), asks the root helper for its version (the harmless
/// handshake verb), and looks for developer tools. It writes, registers, deletes and launches
/// nothing, and it does not disturb a copy of the app that is already running.
///
/// With `--dry-run` it reads the dry-run settings suite and honours `--detect`.
enum StatusCommand {
    static func runAndExit(arguments: [String]) -> Never {
        let box = OutputBox()
        Task.detached {
            let text = await collect(arguments: arguments).render()
            box.set(text)
        }
        // The XPC and notification-centre replies need the main run loop turning.
        while box.get() == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        FileHandle.standardOutput.write(Data(box.get()!.utf8))
        exit(0)
    }

    static func collect(arguments: [String]) async -> StatusReport {
        let dryRun = arguments.contains("--dry-run")
        let options = LaunchOptions(arguments: arguments)
        let suiteName = dryRun ? (options.dataDir.map { ($0 as NSString).appendingPathComponent("defaults.plist") } ?? "com.hetge.CleanMyMini.dryrun")
                               : AppIdentity.bundleID
        let defaults = dryRun ? AppEnvironment.dryRunDefaults(options) : .standard
        let store = UserDefaultsSettingsStore(defaults: defaults)
        let settings = store.load()
        CleanerRegistry.install(settings.customCleaners)
        let historyDirectory = dryRun
            ? (options.dataDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
               ?? FileManager.default.temporaryDirectory.appendingPathComponent("CleanMyMini-dryrun", isDirectory: true))
            : FileHistoryStore.defaultDirectory
        let historyStore = FileHistoryStore(directory: historyDirectory)
        let records = historyStore.recent(limit: Int.max)
        let history = records.count
        // Read-only: the stored totals caught up with the history in memory (nothing is written).
        let totals = FileTotalsStore(directory: historyDirectory).load()?.catchingUp(with: records) ?? CleaningTotals.of(records)
        // `--dry-run --now <date>`: the report as of that moment (the schedule's next run).
        let now = (dryRun ? LaunchOptions.value(after: "--now", in: arguments).flatMap(LaunchOptions.parseDate) : nil) ?? Date()
        let lastClean = records.first.map { r in
            r.date.addingTimeInterval(r.results.reduce(0) { $0 + max(0, $1.seconds) } + settings.cooldownHours * 3600)
        }
        let scheduleNext = ScheduleCalendar.nextRun(settings.schedule, lastSlot: settings.scheduleLastSlot, now: now,
                                                    notBefore: lastClean, calendar: .current)

        let info = Bundle.main.infoDictionary ?? [:]
        let home = SystemPermissionChecker.userHome

        // Root helper: the read-only version verb, timed.
        let client = XPCRootClient()
        let start = Date()
        let ping: StatusReport.HelperPing
        switch await client.daemonVersion() {
        case .success(let v): ping = .answered(version: v, milliseconds: Int(Date().timeIntervalSince(start) * 1000))
        case .failure(let e): ping = .failed(e.message)
        }
        let permissions = await SystemPermissionChecker(root: client).check(settings: settings)

        let detected: Detected
        if dryRun, let raw = LaunchOptions.value(after: "--detect", in: arguments) {
            detected = await FakeDetector(tools: LaunchOptions.parseTools(raw)).detect()
        } else {
            detected = ToolDetector(home: home).detectNow()
        }
        var unavailable: [CleanerID: String] = [:]
        for c in CleanerID.allCases { if let why = detected.unavailableReason(c) { unavailable[c] = why } }

        let keys = await MainActor.run { (UIPreferences.iconDeviceKey, UIPreferences.iconStyleKey, UIPreferences.visibilityKey) }
        let interface: [(String, String)] = [
            ("icon", defaults.string(forKey: keys.0) ?? "default"),
            ("app icon style", defaults.string(forKey: keys.1) ?? "default"),
            ("show in", defaults.string(forKey: keys.2) ?? "default"),
        ]
        var report = StatusReport(
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            settingsSource: suiteName,
            disk: try? SystemDiskReader().read(),
            permissions: permissions,
            helperPing: ping,
            expectedProtocol: CleanRootConstants.protocolVersion,
            detected: detected,
            unavailable: unavailable,
            settings: settings,
            hasSavedSettings: store.hasSavedSettings,
            historyCount: history,
            welcomeDone: defaults.bool(forKey: WelcomeRules.doneKey),
            interface: interface,
            home: home)
        report.scheduleNext = scheduleNext
        report.totals = totals
        return report
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ v: String) { lock.lock(); value = v; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}
