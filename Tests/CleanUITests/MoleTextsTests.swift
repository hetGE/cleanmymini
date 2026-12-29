import XCTest
import CleanCore
@testable import CleanUI

final class MoleTextsTests: XCTestCase {
    let gb: Int64 = 1_000_000_000   // decimal, as the app shows sizes (0.9)
    let utc = TimeZone(identifier: "UTC")!

    func testNamesAndConsequence() {
        XCTAssertEqual(CleanerID.allCases.last, .mole)
        XCTAssertEqual(CleanerID.mole.title, "Mole")
        XCTAssertEqual(CleanerID.mole.subtitle, "App, browser and developer caches")
        XCTAssertFalse(CleanerID.mole.needsRoot)
        XCTAssertEqual(Texts.shortName(.mole), "Mole")
        XCTAssertEqual(Texts.list([.pnpm, .orbstack, .mole]), "pnpm, OrbStack and Mole")
        var r = ActivityReport()
        r.busy = [.mole]
        r.reasons = [.mole: "xcodebuild is running, started by Claude Code."]
        XCTAssertEqual(Texts.bannerTitle(r), "Mole is in use")
        XCTAssertEqual(Texts.bannerLines(r), [
            "xcodebuild is running, started by Claude Code. Cleaning deletes developer caches (derived data, SwiftPM, npm) the build may be using.",
        ])
        XCTAssertEqual(Texts.notificationText(.question(r, freeBytes: 3 * gb)).body,
                       "xcodebuild is running, started by Claude Code. Clean everything, skip Mole, or ask again later?")
    }

    func testEstimateIsALowerBound() {
        XCTAssertTrue(Texts.estimateIsLowerBound(.mole))
        XCTAssertFalse(Texts.estimateIsLowerBound(.pnpm))
        let est: Int64 = 783_100_000           // Mole's 783.1MB reads 783 MB (decimal units, as Mole counts, 0.9)
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: est, mode: .monitoring, estimateIsLowerBound: true),
                       RowTrailing("783 MB+", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: est, mode: .monitoring), RowTrailing("783 MB", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: nil, mode: .monitoring, estimateIsLowerBound: true),
                       RowTrailing("—", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: 0, mode: .monitoring, estimateIsLowerBound: true),
                       RowTrailing("0 MB", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: est, mode: .asking, estimateIsLowerBound: true),
                       RowTrailing("ready", .secondary))
        XCTAssertTrue(Texts.moleEstimateHelp.contains("npm, pnpm, pip and Docker"))
    }

    func testStepFiveOfFive() {
        var steps: [CleanerID: StepStatus] = [:]
        for c in CleanerID.allCases { steps[c] = .done(freedBytes: 0) }
        steps[.mole] = .running
        XCTAssertTrue(Texts.stepPosition(of: .mole, steps: steps) == (CleanerID.allCases.count, CleanerID.allCases.count))
        for c in [CleanerID.xcode, .homebrew, .docker, .trash, .systemLeftovers] { steps[c] = nil }
        XCTAssertTrue(Texts.stepPosition(of: .mole, steps: steps) == (5, 5))
        XCTAssertEqual(Texts.rowTrailing(status: .running, estimate: nil, mode: .cleaning, stepNumber: 5, stepCount: 5).text, "Step 5 of 5")
    }

    func testVisibleCleaners() {
        XCTAssertEqual(Texts.visibleCleaners([:]), CleanerID.allCases)
        XCTAssertEqual(Texts.visibleCleaners([.mole: "Mole is not installed"]),
                       [.powerlog, .appleAI, .systemLeftovers, .xcode, .homebrew, .pnpm, .orbstack, .docker, .trash])
    }

    func testToolFigure() {
        XCTAssertEqual(Texts.freedWithToolReport(.mole, freed: Int64(1.4 * Double(gb)), reported: 1_200_000_000),
                       "freed 1.4 GB · Mole reports 1.2 GB")
        XCTAssertEqual(Texts.freedWithToolReport(.mole, freed: Int64(1.4 * Double(gb)), reported: Int64(1.4 * Double(gb))), "freed 1.4 GB")
        XCTAssertEqual(Texts.freedWithToolReport(.mole, freed: 5, reported: nil), "freed 1 KB")
        let r = CleanerResult(cleaner: .mole, outcome: .success, freedBytes: 2 * gb, toolReportedBytes: 3 * gb)
        XCTAssertEqual(Texts.outcomeLine(r), "Mole: freed 2.0 GB · Mole reports 3.0 GB")
    }

    func testMetaLineShowsBothFigures() {
        let start = Date(timeIntervalSince1970: 1_798_382_103)
        var log = CleanerLog(cleaner: .mole, runID: UUID(), trigger: .manual, startedAt: start)
        log.finishedAt = start.addingTimeInterval(95); log.outcome = .success; log.freedBytes = Int64(1.4 * Double(gb))
        XCTAssertEqual(Texts.logMeta(log, toolReportedBytes: 1_200_000_000, timeZone: utc),
                       "Started 27 Dec, 14:35:03 · 1 min 35 s · freed 1.4 GB · Mole reports 1.2 GB")
        XCTAssertEqual(Texts.logMeta(log, timeZone: utc), "Started 27 Dec, 14:35:03 · 1 min 35 s · freed 1.4 GB")
    }

    func testToolReportedBytesComeFromTheRunsHistory() {
        let run = UUID()
        let log = CleanerLog(cleaner: .mole, runID: run, trigger: .manual, startedAt: Date())
        let record = RunRecord(id: run, date: Date(), trigger: .manual, freeBytesBefore: 0, freeBytesAfter: 0,
                               results: [CleanerResult(cleaner: .pnpm, outcome: .success),
                                         CleanerResult(cleaner: .mole, outcome: .success, toolReportedBytes: 42)])
        XCTAssertEqual(LogRuns.toolReportedBytes(log, history: [record]), 42)
        XCTAssertNil(LogRuns.toolReportedBytes(log, history: []))
        var other = log; other.runID = UUID()
        XCTAssertNil(LogRuns.toolReportedBytes(other, history: [record]))
    }

    func testOldHistoryLinesStillDecode() throws {
        let json = #"{"cleaner":"pnpm","outcome":{"success":{}},"freedBytes":5,"seconds":1}"#
        let r = try JSONDecoder().decode(CleanerResult.self, from: Data(json.utf8))
        XCTAssertNil(r.toolReportedBytes)
        XCTAssertEqual(r.freedBytes, 5)
    }

    func testSettingsCaptions() {
        XCTAssertEqual(Texts.moleCaption(description: "Mole 1.78.0 · /opt/homebrew/bin/mo", unavailable: nil),
                       "Mole 1.78.0 · /opt/homebrew/bin/mo")
        XCTAssertEqual(Texts.moleCaption(description: nil, unavailable: "Mole is not installed"), "Not installed — brew install mole")
        XCTAssertEqual(Texts.moleCaption(description: nil, unavailable: nil), "Installed")
        XCTAssertTrue(Texts.moleTrashOffWarning.contains("empty the Trash"))
        XCTAssertEqual(Texts.moleTrashToggle, "Leave the Trash alone")
    }
}
