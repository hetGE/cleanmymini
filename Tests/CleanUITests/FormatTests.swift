import XCTest
import AppKit
import CleanCore
@testable import CleanUI

final class FormatTests: XCTestCase {
    let gb: Int64 = 1_073_741_824
    let mb: Int64 = 1_048_576
    let utc = TimeZone(identifier: "UTC")!

    func testBytes() {
        XCTAssertEqual(Format.bytes(56 * gb), "56.0 GB")
        XCTAssertEqual(Format.bytes(Int64(1.8 * Double(gb))), "1.8 GB")
        XCTAssertEqual(Format.bytes(240 * mb), "240 MB")
        XCTAssertEqual(Format.bytes(1023 * mb + mb * 7 / 10), "1.0 GB")   // rounds to 1024 MB
        XCTAssertEqual(Format.bytes(0), "0 MB")
        XCTAssertEqual(Format.bytes(-5), "0 MB")
        XCTAssertEqual(Format.bytes(12 * 1024), "12 KB")
        XCTAssertEqual(Format.bytes(10), "1 KB")
    }

    func testEstimateAndCapacity() {
        XCTAssertEqual(Format.estimate(nil), "—")
        XCTAssertEqual(Format.estimate(240 * mb), "240 MB")
        XCTAssertEqual(Format.capacity(228 * gb + 300 * mb), "228 GB")
    }

    func testMenuBar() {
        XCTAssertEqual(Format.menuBar(nil), "—")
        XCTAssertEqual(Format.menuBar(DiskReading(freeBytes: 56 * gb + 200 * mb, totalBytes: 228 * gb)), "56 GB")
        XCTAssertEqual(Format.menuBar(DiskReading(freeBytes: Int64(8.2 * Double(gb)), totalBytes: 228 * gb)), "8.2 GB")
        XCTAssertEqual(Format.menuBar(DiskReading(freeBytes: Int64(3.14 * Double(gb)), totalBytes: 228 * gb)), "3.1 GB")
        XCTAssertEqual(Format.menuBar(DiskReading(freeBytes: Int64(9.97 * Double(gb)), totalBytes: 228 * gb)), "10 GB")
        XCTAssertEqual(Format.menuBar(DiskReading(freeBytes: 10 * gb, totalBytes: 228 * gb)), "10 GB")
    }

    func testGBSetting() {
        XCTAssertEqual(Format.gbSetting(5), "5 GB")
        XCTAssertEqual(Format.gbSetting(7.5), "7.5 GB")
    }

    func testTimeAndDay() {
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 26; c.hour = 14; c.minute = 30
        c.timeZone = utc
        let date = Calendar(identifier: .gregorian).date(from: c)!
        XCTAssertEqual(Format.time(date, timeZone: utc), "14:30")
        XCTAssertEqual(Format.day(date, timeZone: utc), "26 Dec")
        XCTAssertEqual(Format.dayTime(date, timeZone: utc), "26 Dec, 14:30")
    }

    func testUsedFraction() {
        XCTAssertEqual(Format.usedFraction(nil), 0)
        XCTAssertEqual(Format.usedFraction(DiskReading(freeBytes: 0, totalBytes: 0)), 0)
        XCTAssertEqual(Format.usedFraction(DiskReading(freeBytes: 25, totalBytes: 100)), 0.75, accuracy: 1e-9)
        XCTAssertEqual(Format.usedFraction(DiskReading(freeBytes: 200, totalBytes: 100)), 0)
    }

    func testLevel() {
        let s = Settings()   // threshold 5, warn 10
        XCTAssertEqual(DiskLevel.of(freeGB: nil, settings: s), .unknown)
        XCTAssertEqual(DiskLevel.of(freeGB: 56, settings: s), .normal)
        XCTAssertEqual(DiskLevel.of(freeGB: 10, settings: s), .normal)
        XCTAssertEqual(DiskLevel.of(freeGB: 9.9, settings: s), .warning)
        XCTAssertEqual(DiskLevel.of(freeGB: 5, settings: s), .warning)
        XCTAssertEqual(DiskLevel.of(freeGB: 4.99, settings: s), .critical)
        XCTAssertEqual(DiskLevel.of(DiskReading(freeBytes: 3 * gb, totalBytes: 228 * gb), settings: s), .critical)
    }

    func testMenuBarGlyph() {
        XCTAssertEqual(MenuBarGlyph.symbolName(phase: .monitoring, level: .normal), "internaldrive")
        XCTAssertEqual(MenuBarGlyph.symbolName(phase: .monitoring, level: .warning), "internaldrive.fill")
        XCTAssertEqual(MenuBarGlyph.symbolName(phase: .monitoring, level: .critical), "exclamationmark.triangle.fill")
        XCTAssertEqual(MenuBarGlyph.symbolName(phase: .cleaning(.manual, current: nil), level: .critical), "arrow.triangle.2.circlepath")
    }

    func testMenuBarImagesExistAndTint() {
        for name in ["internaldrive", "internaldrive.fill", "exclamationmark.triangle.fill", "arrow.triangle.2.circlepath"] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
        XCTAssertTrue(MenuBarLabel.glyph("internaldrive", tint: nil).isTemplate)
        XCTAssertFalse(MenuBarLabel.glyph("internaldrive.fill", tint: .systemOrange).isTemplate)
    }
}
