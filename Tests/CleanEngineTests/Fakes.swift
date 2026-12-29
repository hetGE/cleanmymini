import Foundation
import CleanCore
@testable import CleanEngine

let GB: Int64 = 1_000_000_000   // decimal, as the app shows sizes (0.9)

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&_value); lock.unlock() }
}

final class FakeDisk: DiskSpaceReading, @unchecked Sendable {
    let free = Locked<Int64>(20 * GB)
    let total: Int64 = 500 * GB
    /// Scripted readings consumed one per read() before falling back to `free`.
    let script = Locked<[Int64]>([])
    var failNext = Locked(false)
    func read() throws -> DiskReading {
        if failNext.value { failNext.value = false; throw NSError(domain: "fake", code: 1) }
        var next: Int64?
        script.mutate { if !$0.isEmpty { next = $0.removeFirst() } }
        if let n = next { free.value = n }
        return DiskReading(freeBytes: free.value, totalBytes: total)
    }
    func setGB(_ gb: Double) { free.value = Int64(gb * Double(GB)) }
}

final class FakeProbe: ActivityProbing, @unchecked Sendable {
    let report = Locked(ActivityReport())
    let calls = Locked(0)
    func probe() async -> ActivityReport { calls.mutate { $0 += 1 }; return report.value }

    func setBusy(_ busy: Set<CleanerID>, containers: Int = 0) {
        var r = ActivityReport()
        r.orbStackRunning = containers > 0 || busy.contains(.orbstack)
        r.runningContainers = containers
        r.busy = busy
        for c in busy { r.reasons[c] = "\(c.title) busy" }
        report.value = r
    }
}

final class FakeRunner: CleanerRunning, @unchecked Sendable {
    let calls = Locked<[CleanerID]>([])
    let freedPerCleaner = Locked<[CleanerID: Int64]>([:])
    let outcomes = Locked<[CleanerID: CleanerOutcome]>([:])
    let estimates = Locked<[CleanerID: Int64]>([:])
    let daemonStatus = Locked(RootDaemonStatus.notRegistered)
    /// Extra output lines per cleaner, sent after "running <id>".
    let output = Locked<[CleanerID: [String]]>([:])
    let estimateCalls = Locked<[CleanerID]>([])
    /// Cleaners reported unavailable. Mole is "not installed" by default, so tests written for the
    /// original four cleaners keep their meaning; Mole tests clear it. The cleaners of 0.4 are
    /// unavailable too (as on a Mac without those tools); their tests set `unavailable` themselves.
    let unavailable = Locked<[CleanerID: String]>(FakeRunner.originalWorld)
    static let originalWorld: [CleanerID: String] = [
        .mole: "Mole is not installed", .xcode: "Xcode is not installed", .homebrew: "Homebrew is not installed",
        .docker: "Docker Desktop is not installed", .trash: "not used by these tests",
        .systemLeftovers: "not used by these tests",
    ]
    let disk: FakeDisk
    /// Called on the main actor while the cleaner "runs".
    var duringRun: (@MainActor (CleanerID) -> Void)?
    init(disk: FakeDisk) { self.disk = disk }

    func estimate(_ cleaner: CleanerID, settings: Settings) async -> Int64? {
        estimateCalls.mutate { $0.append(cleaner) }
        return estimates.value[cleaner]
    }

    /// The settings each cleaner's last run was handed.
    let runSettings = Locked<[CleanerID: Settings]>([:])

    func run(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerResult {
        calls.mutate { $0.append(cleaner) }
        runSettings.mutate { $0[cleaner] = settings }
        onOutput("running \(cleaner.rawValue)")
        for line in output.value[cleaner] ?? [] { onOutput(line) }
        if let hook = duringRun { await hook(cleaner) }
        let freed = freedPerCleaner.value[cleaner] ?? 0
        disk.free.mutate { $0 += freed }
        return CleanerResult(cleaner: cleaner, outcome: outcomes.value[cleaner] ?? .success, freedBytes: 0, seconds: 1)
    }

    func rootDaemonStatus() async -> RootDaemonStatus { daemonStatus.value }
    func availability(_ cleaner: CleanerID) async -> String? { unavailable.value[cleaner] }

    let previewCalls = Locked<[CleanerID]>([])
    /// Preview figures; falls back to `estimates`.
    let previews = Locked<[CleanerID: PreviewResult]>([:])
    func preview(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        previewCalls.mutate { $0.append(cleaner) }
        onOutput("would remove \(cleaner.rawValue) things")
        return previews.value[cleaner]
            ?? PreviewResult(cleaner: cleaner, outcome: .success, bytes: estimates.value[cleaner], bound: .about, seconds: 1)
    }
}

final class FakeNotifier: Notifying, @unchecked Sendable {
    let posted = Locked<[AppNotification]>([])
    let withdrawn = Locked(0)
    func post(_ notification: AppNotification) { posted.mutate { $0.append(notification) } }
    func withdrawQuestion() { withdrawn.mutate { $0 += 1 } }

    var questions: Int { posted.value.filter { if case .question = $0 { return true }; return false }.count }
    var stillLows: Int { posted.value.filter { if case .stillLow = $0 { return true }; return false }.count }
    var finished: [RunRecord] { posted.value.compactMap { if case .cleaningFinished(let r) = $0 { return r }; return nil } }
}

final class FakeClock: CleanCore.Clock, @unchecked Sendable {
    let current = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    let sleeps = Locked<[Double]>([])
    func now() -> Date { current.value }
    func sleep(seconds: Double) async { sleeps.mutate { $0.append(seconds) }; await Task.yield() }
    func advance(_ s: TimeInterval) { current.mutate { $0 = $0.addingTimeInterval(s) } }
}

final class MemorySettingsStore: SettingsStoring, @unchecked Sendable {
    /// An app that has been reviewed already (the first-preview rule has its own tests).
    let stored = Locked(Settings.reviewed())
    let saved = Locked(true)
    var hasSavedSettings: Bool { saved.value }
    func load() -> Settings { stored.value }
    func save(_ settings: Settings) { stored.value = settings; saved.value = true }
}

extension Settings {
    /// Defaults, with the first preview already seen.
    static func reviewed() -> Settings { var s = Settings(); s.cleaningReviewed = true; return s }
}

final class MemoryHistoryStore: HistoryStoring, @unchecked Sendable {
    let records = Locked<[RunRecord]>([])
    func append(_ record: RunRecord) { records.mutate { $0.append(record) } }
    func recent(limit: Int) -> [RunRecord] { Array(records.value.reversed().prefix(limit)) }
}
