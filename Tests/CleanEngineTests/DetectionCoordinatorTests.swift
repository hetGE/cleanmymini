import XCTest
import CleanCore
@testable import CleanEngine

private struct FixedDetector: ToolDetecting {
    let detected: Detected
    func detect() async -> Detected { detected }
}

@MainActor
final class DetectionCoordinatorTests: XCTestCase {
    func makeCoordinator(_ detected: Detected?) -> (Coordinator, AppState, FakeRunner) {
        let state = AppState()
        let disk = FakeDisk()
        let runner = FakeRunner(disk: disk)
        runner.unavailable.value = [:]
        let c = Coordinator(state: state, disk: disk, probe: FakeProbe(), runner: runner,
                            settingsStore: MemorySettingsStore(), history: MemoryHistoryStore(),
                            notifier: FakeNotifier(), clock: FakeClock(),
                            detector: detected.map(FixedDetector.init(detected:)))
        return (c, state, runner)
    }

    func testNoDetectorLeavesAvailabilityToTheRunner() async {
        let (c, state, _) = makeCoordinator(nil)
        await c.refreshAvailability()
        XCTAssertEqual(state.unavailable, [:])
        XCTAssertNil(state.detected)
    }

    func testMissingToolsMakeTheirCleanersUnavailable() async {
        let (c, state, runner) = makeCoordinator(Detected())          // a Mac with no developer tools
        runner.estimates.value = [.powerlog: 1, .appleAI: 2, .pnpm: 3, .orbstack: 4, .mole: 5]
        await c.refreshEstimatesNow()
        XCTAssertEqual(state.detected, Detected())
        XCTAssertEqual(state.unavailable, [.pnpm: "pnpm is not installed", .orbstack: "OrbStack is not installed",
                                           .mole: "Mole is not installed", .xcode: "Xcode is not installed",
                                           .homebrew: "Homebrew is not installed", .docker: "Docker Desktop is not installed"])
        XCTAssertEqual(Set(runner.estimateCalls.value), [.powerlog, .appleAI, .systemLeftovers], "unavailable cleaners are never estimated")
    }

    func testInstalledToolsKeepTheirCleaners() async {
        let found = Detected(tools: [.pnpm: DetectedTool(tool: .pnpm, executable: "/opt/homebrew/bin/pnpm"),
                                     .orbstack: DetectedTool(tool: .orbstack, app: "/Applications/OrbStack.app")])
        let (c, state, _) = makeCoordinator(found)
        await c.refreshAvailability()
        XCTAssertEqual(state.unavailable, [.mole: "Mole is not installed", .xcode: "Xcode is not installed",
                                           .homebrew: "Homebrew is not installed", .docker: "Docker Desktop is not installed"])
    }

    func testRunnerReasonWins() async {
        let (c, state, runner) = makeCoordinator(.everything)
        runner.unavailable.value = [.mole: "Mole is broken"]
        await c.refreshAvailability()
        XCTAssertEqual(state.unavailable, [.mole: "Mole is broken"])
    }

    func testPreviewOnABareMacCoversOnlyTheMacOSCleaners() async {
        let (c, state, runner) = makeCoordinator(Detected())
        c.preview(nil)
        await c.waitForActions()
        XCTAssertEqual(state.preview?.cleaners, [.powerlog, .appleAI, .systemLeftovers])
        XCTAssertEqual(runner.previewCalls.value, [.powerlog, .appleAI, .systemLeftovers])
    }
}

final class StatusReportTests: XCTestCase {
    func report(home: String = "/Users/someone") -> StatusReport {
        var s = Settings()
        s.enabledCleaners.remove(.orbstack)
        let detected = Detected(tools: [
            .xcode: DetectedTool(tool: .xcode, app: "/Applications/Xcode.app", dataFolders: ["\(home)/Library/Developer/Xcode/DerivedData"]),
            .npm: DetectedTool(tool: .npm, dataFolders: ["\(home)/.npm"]),
            .pnpm: DetectedTool(tool: .pnpm, executable: "\(home)/Library/pnpm/pnpm"),
        ])
        var unavailable: [CleanerID: String] = [:]
        for c in CleanerID.allCases { if let why = detected.unavailableReason(c) { unavailable[c] = why } }
        let permissions = PermissionReport(items: [
            PermissionItem(id: .rootHelper, state: .granted),
            PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list \(home)/Library/Biome"),
        ], checkedAt: Date())
        return StatusReport(version: "0.3.0", build: "3", settingsSource: "com.hetge.CleanMyMini",
                            disk: DiskReading(freeBytes: 42_000_000_000, totalBytes: 500_000_000_000),
                            permissions: permissions, helperPing: .answered(version: "3", milliseconds: 12),
                            expectedProtocol: "3", detected: detected, unavailable: unavailable, settings: s,
                            hasSavedSettings: true, historyCount: 1, welcomeDone: false,
                            interface: [("show in", "menubar")], home: home)
    }

    func testRenderShowsEverySectionWithoutTheHomePath() {
        let text = report().render()
        XCTAssertFalse(text.contains("/Users/someone"), text)
        XCTAssertTrue(text.contains("CleanMyMini 0.3.0 (build 3)"))
        XCTAssertTrue(text.contains("Free space: 42.0 GB of 500.0 GB"))
        XCTAssertTrue(text.contains("answered: protocol 3 (matches this build), 12 ms"))
        XCTAssertTrue(text.contains("(Cannot list ~/Library/Biome)"))
        XCTAssertTrue(text.contains("Xcode           installed  /Applications/Xcode.app, ~/Library/Developer/Xcode/DerivedData"))
        XCTAssertTrue(text.contains("npm             data only  ~/.npm"))
        XCTAssertTrue(text.contains("Bun             not found"))
        XCTAssertTrue(text.contains("OrbStack        unavailable: OrbStack is not installed"))
        XCTAssertTrue(text.contains("pnpm store      on"))
        XCTAssertTrue(text.contains("Cleaning reviewed no, welcome not shown yet, history 1 clean"))
        XCTAssertTrue(text.contains("OrbStack mode prune"))
        XCTAssertTrue(text.contains("show in menubar"))
    }

    func testHelperThatDoesNotAnswer() {
        var r = report()
        r.helperPing = .failed("root daemon did not reply in time")
        XCTAssertTrue(r.render().contains("Root helper ping          no answer: root daemon did not reply in time"))
        r.helperPing = .answered(version: "2", milliseconds: 5)
        XCTAssertTrue(r.render().contains("protocol 2 (this build speaks 3)"))
    }

    func testAbbreviate() {
        let r = report(home: "/Users/a")
        XCTAssertEqual(r.abbreviate("/Users/a"), "~")
        XCTAssertEqual(r.abbreviate("/Users/a/x"), "~/x")
        XCTAssertEqual(r.abbreviate("/Users/ab/x"), "/Users/ab/x")
        XCTAssertEqual(r.abbreviate("/opt/homebrew/bin/mo"), "/opt/homebrew/bin/mo")
    }
}
