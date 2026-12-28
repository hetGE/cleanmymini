import XCTest
import CleanCore
@testable import CleanEngine

/// Mole: the fifth, optional cleaner (FakeRunner reports it unavailable unless a test clears that).
@MainActor
final class MoleCoordinatorTests: XCTestCase {
    struct SUT {
        let c: Coordinator
        let state: AppState
        let disk: FakeDisk
        let probe: FakeProbe
        let runner: FakeRunner
        let clock: FakeClock
        let history: MemoryHistoryStore
    }

    func makeSUT(moleInstalled: Bool, freeGB: Double = 20) -> SUT {
        let state = AppState()
        let disk = FakeDisk(); disk.setGB(freeGB)
        let probe = FakeProbe()
        let runner = FakeRunner(disk: disk)
        if moleInstalled { runner.unavailable.value[.mole] = nil }
        let clock = FakeClock()
        let history = MemoryHistoryStore()
        let c = Coordinator(state: state, disk: disk, probe: probe, runner: runner, settingsStore: MemorySettingsStore(),
                            history: history, notifier: FakeNotifier(), clock: clock)
        return SUT(c: c, state: state, disk: disk, probe: probe, runner: runner, clock: clock, history: history)
    }

    let four: [CleanerID] = [.powerlog, .appleAI, .pnpm, .orbstack]

    func testMoleRunsLastAndItsOwnFigureIsKept() async {
        let s = makeSUT(moleInstalled: true)
        s.runner.freedPerCleaner.value = [.mole: 2 * GB]
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four + [.mole])
        XCTAssertEqual(s.state.runCleaners, four + [.mole])
        let record = s.history.records.value.last
        XCTAssertEqual(record?.results.map(\.cleaner), four + [.mole])
        XCTAssertEqual(record?.results.last?.freedBytes, 2 * GB)
    }

    func testToolReportedBytesSurviveIntoHistory() async {
        final class ReportingRunner: CleanerRunning, @unchecked Sendable {
            func estimate(_ cleaner: CleanerID, settings: Settings) async -> Int64? { nil }
            func run(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerResult {
                CleanerResult(cleaner: cleaner, outcome: .success, toolReportedBytes: cleaner == .mole ? 1_200_000_000 : nil)
            }
            func rootDaemonStatus() async -> RootDaemonStatus { .notRegistered }
        }
        let history = MemoryHistoryStore()
        let c = Coordinator(state: AppState(), disk: FakeDisk(), probe: FakeProbe(), runner: ReportingRunner(),
                            settingsStore: MemorySettingsStore(), history: history, notifier: FakeNotifier(), clock: FakeClock())
        c.runSingle(.mole)
        await c.waitForActions()
        XCTAssertEqual(history.records.value.last?.results.map(\.toolReportedBytes), [1_200_000_000])
    }

    func testNotInstalledIsNeverRunEstimatedOrListed() async {
        let s = makeSUT(moleInstalled: false)
        await s.c.refreshEstimatesNow()
        XCTAssertEqual(s.state.unavailable, FakeRunner.originalWorld)
        XCTAssertFalse(s.runner.estimateCalls.value.contains(.mole))
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four)
        XCTAssertEqual(s.state.runCleaners, four)
        XCTAssertEqual(s.history.records.value.last?.results.map(\.cleaner), four)      // no failure, no skip
        XCTAssertNil(s.state.logs[.mole])
        s.c.runSingle(.mole)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four)
    }

    func testInstallingOrRemovingMoleIsNoticedAtTheNextRun() async {
        let s = makeSUT(moleInstalled: false)
        await s.c.refreshEstimatesNow()
        s.runner.unavailable.value[.mole] = nil
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four + [.mole])
        XCTAssertNil(s.state.unavailable[.mole])
        s.runner.unavailable.value[.mole] = "Mole is not installed"
        s.runner.calls.value = []
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four)
        XCTAssertEqual(s.state.unavailable[.mole], "Mole is not installed")
    }

    func testMoleEstimateIsCachedForThirtyMinutesButRefreshedAfterARun() async {
        let s = makeSUT(moleInstalled: true)
        s.runner.estimates.value = [.mole: 783_100_000, .pnpm: 5]
        func moleEstimates() -> Int { s.runner.estimateCalls.value.filter { $0 == .mole }.count }

        await s.c.refreshEstimatesNow()
        XCTAssertEqual(moleEstimates(), 1)
        XCTAssertEqual(s.state.estimates[.mole], 783_100_000)
        s.clock.advance(10 * 60)
        await s.c.refreshEstimatesNow()
        XCTAssertEqual(moleEstimates(), 1)                                   // cached
        XCTAssertEqual(s.runner.estimateCalls.value.filter { $0 == .pnpm }.count, 2)   // the others are not
        XCTAssertEqual(s.state.estimates[.mole], 783_100_000)
        s.clock.advance(21 * 60)
        await s.c.refreshEstimatesNow()
        XCTAssertEqual(moleEstimates(), 2)

        // A run that included Mole measures it again at once.
        s.c.runSingle(.mole)
        await s.c.waitForActions()
        await s.c.waitForEstimates()
        XCTAssertEqual(moleEstimates(), 3)
        // … and that counts as fresh for the next refresh.
        s.clock.advance(5 * 60)
        await s.c.refreshEstimatesNow()
        XCTAssertEqual(moleEstimates(), 3)
    }

    func testBusyBuildAsksAndSkipMoleRunsTheRest() async {
        let s = makeSUT(moleInstalled: true)
        var r = ActivityReport()
        r.busy = [.mole]
        r.reasons = [.mole: "xcodebuild is running, started by Claude Code."]
        s.probe.report.value = r
        s.c.cleanAllNow()
        await s.c.waitForActions()
        guard case .asking(let report) = s.state.phase else { return XCTFail("\(s.state.phase)") }
        XCTAssertEqual(report.busy, [.mole])
        XCTAssertEqual(s.state.steps[.mole], .held("xcodebuild is running, started by Claude Code."))
        s.c.answer(.skipBusy)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four)
        XCTAssertEqual(s.history.records.value.last?.results.last, CleanerResult(cleaner: .mole, outcome: .skipped("in use")))
        XCTAssertEqual(s.state.logs[.mole]?.outcome, .skipped("in use"))
    }

    /// A build makes Xcode and Mole busy. With Mole on, the Xcode step leaves everything to Mole, so
    /// only Mole is asked about; with Mole off, the Xcode step itself is held.
    func testAStepLeftToMoleIsNotAskedAbout() async {
        let s = makeSUT(moleInstalled: true)
        s.runner.unavailable.value[.xcode] = nil
        var settings = Settings.reviewed(); settings.enabledCleaners.insert(.xcode)
        s.c.updateSettings(settings)
        var r = ActivityReport()
        r.busy = [.mole, .xcode]
        r.reasons = [.mole: "xcodebuild is running.", .xcode: "xcodebuild is running."]
        s.probe.report.value = r
        s.c.cleanAllNow()
        await s.c.waitForActions()
        guard case .asking(let report) = s.state.phase else { return XCTFail("\(s.state.phase)") }
        XCTAssertEqual(report.busy, [.mole])
        XCTAssertEqual(s.state.steps[.xcode], .pending)
        s.c.answer(.notNow)

        settings.enabledCleaners.remove(.mole)
        s.c.updateSettings(settings)
        s.c.cleanAllNow()
        await s.c.waitForActions()
        guard case .asking(let alone) = s.state.phase else { return XCTFail("\(s.state.phase)") }
        XCTAssertTrue(alone.busy.contains(.xcode))
        XCTAssertEqual(s.state.steps[.xcode], .held("xcodebuild is running."))
    }

    func testStopAtTargetSkipsMole() async {
        var settings = Settings.reviewed()
        settings.stopAtTargetGB = 30
        let s = makeSUT(moleInstalled: true, freeGB: 20)
        s.c.updateSettings(settings)
        s.runner.freedPerCleaner.value = [.orbstack: 15 * GB]
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four)
        XCTAssertEqual(s.state.steps[.mole], .skipped("target reached"))
    }
}

final class MoleSettingsTests: XCTestCase {
    func freshDefaults() -> UserDefaults {
        let name = "CleanEngineTests.mole.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testFreshSettings() {
        let s = Settings()
        XCTAssertTrue(s.enabledCleaners.contains(.mole))
        XCTAssertTrue(s.moleLeaveTrash)
        XCTAssertEqual(s.knownCleaners, Set(CleanerID.allCases))
    }

    func testSettingsFromBeforeMoleTurnItOnOnce() throws {
        let d = freshDefaults()
        let store = UserDefaultsSettingsStore(defaults: d)
        // Saved by the previous version: no moleLeaveTrash, no knownCleaners; OrbStack turned off.
        let old = #"{"thresholdGB":5,"warnGB":10,"cooldownHours":6,"snoozeMinutes":30,"enabledCleaners":["powerlog","appleAI","pnpm"],"orbMode":"prune","appleAIIncludeModelBundles":true,"launchAtLogin":true,"autoCleanEnabled":true}"#
        d.set(Data(old.utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        var s = store.load()
        XCTAssertEqual(s.enabledCleaners, [.powerlog, .appleAI, .pnpm, .mole])   // OrbStack stays off, Mole is new
        XCTAssertTrue(s.moleLeaveTrash)
        XCTAssertEqual(s.orbMode, .prune)
        XCTAssertEqual(s.knownCleaners, Set(CleanerID.allCases))

        // The user turns Mole off: it stays off on the next launch.
        s.enabledCleaners.remove(.mole)
        store.save(s)
        XCTAssertFalse(store.load().enabledCleaners.contains(.mole))
    }

    func testOldBlobWithABadValueStillMigrates() {
        let d = freshDefaults()
        let store = UserDefaultsSettingsStore(defaults: d)
        d.set(Data(#"{"enabledCleaners":["pnpm"],"orbMode":"bogus"}"#.utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        XCTAssertEqual(store.load().enabledCleaners, [.pnpm, .mole])
    }

    /// Since 0.4 an unknown id (a newer version's cleaner, or a user-defined one) is kept, so
    /// going back and forth between versions loses nothing; no registry entry means it never runs.
    func testUnknownCleanerNamesAreKeptButNeverRun() throws {
        let json = #"{"enabledCleaners":["pnpm","future"],"knownCleaners":["powerlog","appleAI","pnpm","orbstack","mole","future"]}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        XCTAssertEqual(s.enabledCleaners, [.pnpm, CleanerID("future")])
        XCTAssertFalse(CleanerID.allCases.contains(CleanerID("future")))
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.enabledCleaners, s.enabledCleaners)
    }

    func testRoundTrip() throws {
        var s = Settings()
        s.moleLeaveTrash = false
        s.enabledCleaners = [.mole]
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }
}

final class MoleBusyTests: XCTestCase {
    let k = ActivityClassifier()
    func entry(_ c: String) -> ProcessEntry { ProcessEntry(pid: 2, ppid: 1, command: c) }

    func testBuildsThatMakeMoleBusy() {
        let yes: [(String, String)] = [
            ("/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme App build", "xcodebuild"),
            ("/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-build --scratch-path x", "swift-build"),
            ("/Applications/Xcode.app/.../usr/bin/swift-frontend -frontend -c a.swift", "swift-frontend"),
            ("/usr/bin/clang -c x.c -o x.o", "clang"),
            ("/Users/x/.cargo/bin/cargo build --release", "cargo"),
            ("/Users/x/.rustup/toolchains/stable/bin/rustc --crate-name foo", "rustc"),
            ("pnpm install", "pnpm install"),
            ("pnpm build", "pnpm build"),
            ("pnpm run build", "pnpm run build"),
            ("node /opt/homebrew/lib/node_modules/npm/bin/npm-cli.js ci", "npm ci"),
            ("npm install", "npm install"),
            ("npm run build", "npm run build"),
            ("yarn", "yarn install"),
            ("node /x/.yarn/releases/yarn.js add react", "yarn add"),
            ("node /x/node_modules/next/dist/bin/next dev", "next"),
            ("next-server (v15.1.2)", "next-server"),
            ("node /x/node_modules/.bin/vite", "vite"),
            ("node /x/node_modules/vite/bin/vite.js build", "vite"),
            ("/x/node_modules/.bin/turbo run build", "turbo"),
            ("node /x/node_modules/webpack/bin/webpack.js --watch", "webpack"),
            ("/opt/homebrew/bin/uv pip install -r req.txt", "uv pip install"),
            ("uv sync", "uv sync"),
            ("/usr/bin/python3 -m pip install foo", "pip install"),
            ("pip3 install requests", "pip install"),
            ("docker build -t x .", "docker build"),
            ("docker buildx build .", "docker build"),
            ("docker compose build", "docker build"),
        ]
        for (cmd, name) in yes { XCTAssertEqual(k.buildDescription(entry(cmd)), name, cmd) }
    }

    func testNotBuilds() {
        let no = ["claude", "codex", "node /usr/local/lib/node_modules/@openai/codex/bin/codex.js", "pnpm dev", "pnpm exec vitest",
                  "npm view react", "yarn why react", "uv run pytest", "pip list", "python3 script.py",
                  "docker ps", "docker compose up", "clangd --background-index", "swift --version", "vim Cargo.toml",
                  "/bin/zsh -c xcodebuild", "sourcekit-lsp", "git status"]
        for cmd in no { XCTAssertNil(k.buildDescription(entry(cmd)), cmd) }
    }

    func testReasonNamesTheOutermostBuildAndTheAgent() {
        let procs = ProcessTableParser.parse("""
            100 1 /Users/x/.local/bin/claude
            110 100 /bin/zsh -c xcodebuild -scheme App
            111 110 /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme App
            112 111 /usr/bin/clang -c a.c
            113 111 /x/swift-frontend -frontend -c b.swift
            """)
        let r = k.classify(orbStackRunning: false, runningContainers: 0, processes: procs, secondsSinceUserInput: nil)
        XCTAssertEqual(r.busy, [.mole, .xcode])        // the Xcode cleaner waits for the build too
        XCTAssertEqual(r.reasons[.mole], "xcodebuild is running, started by Claude Code.")
        XCTAssertEqual(r.reasons[.xcode], "xcodebuild is running, started by Claude Code.")
    }

    func testSeveralBuilds() {
        let procs = ProcessTableParser.parse("1 0 launchd\n5 1 cargo build\n6 1 xcodebuild\n7 1 uv sync")
        let r = k.classify(orbStackRunning: false, runningContainers: 0, processes: procs, secondsSinceUserInput: nil)
        XCTAssertEqual(r.reasons[.mole], "3 builds are running (cargo, xcodebuild…).")
        let two = k.classify(orbStackRunning: false, runningContainers: 0,
                             processes: ProcessTableParser.parse("5 1 clang -c a\n6 1 clang -c b"), secondsSinceUserInput: nil)
        XCTAssertEqual(two.reasons[.mole], "2 clang processes are running.")
    }

    func testAnIdleAgentSessionAloneIsNotBusy() {
        let procs = ProcessTableParser.parse("100 1 claude\n200 1 codex\n300 100 /bin/zsh")
        let r = k.classify(orbStackRunning: false, runningContainers: 0, processes: procs, secondsSinceUserInput: nil)
        XCTAssertTrue(r.busy.isEmpty)
        XCTAssertEqual(r.agentSessions, ["Claude Code", "Codex"])
    }
}
