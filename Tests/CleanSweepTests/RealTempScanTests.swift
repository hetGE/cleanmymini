@testable import CleanSweep
import Foundation
import XCTest

/// `CLEANMYMINI_REAL_SCAN=<report file> swift test --filter RealTempScanTests`: the user part's
/// listing of THIS Mac's temporary folder at 1, 7 and 30 days. Read-only: only `scan()` is called
/// (it opens, reads and stats; `remove` is never reached from here).
final class RealTempScanTests: XCTestCase {
    func testRealScanIsReadOnly() throws {
        guard let out = ProcessInfo.processInfo.environment["CLEANMYMINI_REAL_SCAN"] else {
            throw XCTSkip("set CLEANMYMINI_REAL_SCAN=<report file> to scan this Mac's temporary folder (read-only)")
        }
        let temp = try XCTUnwrap(UserTempSweep.Environment.userTempFolder())
        var lines: [String] = ["temp folder: <user temp>", ""]
        func mb(_ b: Int64) -> String { String(format: "%.1f MB", Double(b) / 1e6) }
        for days in [1, 7, 30] {
            let started = Date()
            let scan = UserTempSweep(staleDays: days, environment: UserTempSweep.Environment(tempRoot: temp)).scan()
            lines.append("== stale after \(days) day(s): scan \(String(format: "%.2f", Date().timeIntervalSince(started))) s, open-files check (lsof) \(String(format: "%.2f", scan.openFilesSeconds)) s, could not check: \(scan.inUseUnknown)")
            for rule in UserTempSweep.Rule.allCases {
                let items = scan.items(rule)
                lines.append("\(rule.rawValue): \(items.count) items, \(mb(items.reduce(0) { $0 + $1.bytes }))"
                             + (scan.budgetRanOut.contains(rule) ? " (time limit reached)" : "")
                             + (scan.refused.contains(rule) ? " (refused)" : "")
                             + (rule == .simulatorTemp && scan.simulatorsUnknown ? " (simctl unavailable)" : ""))
                let skips = (scan.skipped[rule] ?? [:]).sorted { $0.value > $1.value }.map { "\($0.key.rawValue) \($0.value)" }
                if !skips.isEmpty { lines.append("   held back: " + skips.joined(separator: ", ") + " (\(mb(scan.skippedBytes[rule] ?? 0)) in files/folders counted)") }
                if rule != .simulatorTemp {
                    for i in items.sorted(by: { $0.bytes > $1.bytes }).prefix(8) { lines.append("     \(mb(i.bytes))  \(i.name)") }
                }
            }
            lines.append("")
        }
        try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
}
