import XCTest
import AppKit
@testable import CleanUI

final class MacKindTests: XCTestCase {
    // MARK: Detection

    func testMarketingNames() {
        XCTAssertEqual(MacKind.family(of: "Mac mini (2024)"), .mini)
        XCTAssertEqual(MacKind.family(of: "Mac mini (M2 Pro, 2023)"), .mini)
        XCTAssertEqual(MacKind.family(of: "Mac Studio (2025)"), .studio)
        XCTAssertEqual(MacKind.family(of: "MacBook Pro (14-inch, M4, 2024)"), .macbook)
        XCTAssertEqual(MacKind.family(of: "MacBook Air (15-inch, M3, 2024)"), .macbook)
        XCTAssertEqual(MacKind.family(of: "MacBook (Retina, 12-inch, 2017)"), .macbook)
        XCTAssertEqual(MacKind.family(of: "iMac (24-inch, 2024)"), .imac)
        XCTAssertEqual(MacKind.family(of: "iMac Pro"), .imac)
        XCTAssertNil(MacKind.family(of: "Mac Pro (2023)"))
        XCTAssertNil(MacKind.family(of: ""))
    }

    func testModelIdentifiers() {
        XCTAssertEqual(MacKind.family(of: "Macmini9,1"), .mini)
        XCTAssertEqual(MacKind.family(of: "MacBookPro18,3"), .macbook)
        XCTAssertEqual(MacKind.family(of: "MacBookAir10,1"), .macbook)
        XCTAssertEqual(MacKind.family(of: "iMac21,1"), .imac)
        XCTAssertEqual(MacKind.family(of: "iMacPro1,1"), .imac)
        XCTAssertNil(MacKind.family(of: "Mac16,10"), "modern identifiers say nothing")
        XCTAssertNil(MacKind.family(of: "MacPro7,1"))
    }

    func testDetectPrefersTheProductNameAndFallsBackToTheMini() {
        XCTAssertEqual(MacKind.detect(productName: "Mac Studio (2023)", model: "Mac14,13"), .studio)
        XCTAssertEqual(MacKind.detect(productName: "MacBook Air (13-inch, M2, 2022)", model: "Macmini9,1"), .macbook)
        XCTAssertEqual(MacKind.detect(productName: nil, model: "MacBookPro16,1"), .macbook)
        XCTAssertEqual(MacKind.detect(productName: nil, model: "iMac20,1"), .imac)
        XCTAssertEqual(MacKind.detect(productName: "Mac Pro (2023)", model: "Mac14,8"), .mini)
        XCTAssertEqual(MacKind.detect(productName: nil, model: "Mac16,10"), .mini)
        XCTAssertEqual(MacKind.detect(productName: nil, model: nil), .mini)
    }

    func testThisMac() {
        XCTAssertNotNil(SystemModel.hardwareModel())
        XCTAssertEqual(MacKind.current, MacKind.detect(productName: SystemModel.productName(), model: SystemModel.hardwareModel()))
        print("this Mac: product \(SystemModel.productName() ?? "nil"), model \(SystemModel.hardwareModel() ?? "nil") -> \(MacKind.current)")
    }

    func testNames() {
        XCTAssertEqual(MacKind.allCases.map(\.name), ["Mac mini", "Mac Studio", "MacBook", "iMac"])
    }
}

@MainActor
final class IconPreferenceTests: XCTestCase {
    var suiteName = ""
    var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "CleanMyMini.tests.icon.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testAutomaticByDefault() {
        let p = IconPreference(defaults: defaults, detected: .macbook)
        XCTAssertNil(p.choice)
        XCTAssertEqual(p.device, .macbook)
        XCTAssertEqual(p.title(for: nil), "Automatic (MacBook)")
        XCTAssertEqual(p.title(for: .studio), "Mac Studio")
        XCTAssertNil(defaults.string(forKey: IconPreference.defaultsKey), "nothing written until the user chooses")
    }

    func testChoiceRoundTrips() {
        let p = IconPreference(defaults: defaults, detected: .mini)
        p.choice = .studio
        XCTAssertEqual(defaults.string(forKey: IconPreference.defaultsKey), "studio")
        XCTAssertEqual(p.device, .studio)
        let again = IconPreference(defaults: defaults, detected: .mini)
        XCTAssertEqual(again.choice, .studio)
        again.choice = nil
        XCTAssertEqual(defaults.string(forKey: IconPreference.defaultsKey), "auto")
        XCTAssertNil(IconPreference(defaults: defaults, detected: .imac).choice)
        XCTAssertEqual(IconPreference(defaults: defaults, detected: .imac).device, .imac)
        for kind in MacKind.allCases {
            p.choice = kind
            XCTAssertEqual(IconPreference(defaults: defaults, detected: .mini).choice, kind)
        }
    }

    func testUnknownStoredValueIsAutomatic() {
        defaults.set("macpro", forKey: IconPreference.defaultsKey)
        XCTAssertNil(IconPreference(defaults: defaults, detected: .mini).choice)
    }

    func testParse() {
        XCTAssertEqual(IconPreference.parse("auto"), .some(nil))
        XCTAssertEqual(IconPreference.parse("Automatic"), .some(nil))
        XCTAssertEqual(IconPreference.parse("iMac"), .some(.imac))
        XCTAssertEqual(IconPreference.parse("macbook"), .some(.macbook))
        XCTAssertTrue(IconPreference.parse("bogus") == nil)
        XCTAssertTrue(IconPreference.parse(nil) == nil)
    }

    func testChangesAreObservable() {
        let p = IconPreference(defaults: defaults, detected: .mini)
        final class Flag: @unchecked Sendable { var on = false }
        let changed = Flag()
        _ = withObservationTracking { p.device } onChange: { changed.on = true }
        p.choice = .imac
        XCTAssertTrue(changed.on)
    }

    func testAppIconFileNames() {
        XCTAssertEqual(AppIconImages.fileName(for: .mini, dark: false), "AppIcon-mini-light.png")
        XCTAssertEqual(AppIconImages.fileName(for: .mini, dark: true), "AppIcon-mini-dark.png")
        XCTAssertEqual(AppIconImages.fileName(for: .studio, dark: true), "AppIcon-studio-dark.png")
        XCTAssertEqual(AppIconImages.fileName(for: .macbook, dark: false), "AppIcon-macbook-light.png")
        XCTAssertEqual(AppIconImages.fileName(for: .imac, dark: true), "AppIcon-imac-dark.png")
        let all = Set(MacKind.allCases.flatMap { k in [false, true].map { AppIconImages.fileName(for: k, dark: $0) } })
        XCTAssertEqual(all.count, 8)
    }

    func testDarkAppearances() {
        XCTAssertFalse(AppIconImages.isDark(NSAppearance(named: .aqua)!))
        XCTAssertTrue(AppIconImages.isDark(NSAppearance(named: .darkAqua)!))
        XCTAssertFalse(AppIconImages.isDark(NSAppearance(named: .accessibilityHighContrastAqua)!))
        XCTAssertTrue(AppIconImages.isDark(NSAppearance(named: .accessibilityHighContrastDarkAqua)!))
    }

    func testAppIconFallsBackWhenTheBundleHasNone() {
        // The test bundle carries no DeviceIcons.
        for kind in MacKind.allCases {
            XCTAssertNil(AppIconImages.image(for: kind, dark: false, bundle: Bundle(for: Self.self)))
            XCTAssertNil(AppIconImages.image(for: kind, dark: true, bundle: Bundle(for: Self.self)))
        }
        XCTAssertNil(IconPreference(defaults: defaults, detected: .imac).appIcon(dark: true),
                     "the test runner's main bundle has no DeviceIcons either")
    }

    func testAppIconLoadsFromABundleWithDeviceIcons() throws {
        // A minimal bundle holding only the dark Mac Studio: that one loads, the light one does not.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AppIconTest-\(UUID().uuidString).bundle")
        let resources = dir.appendingPathComponent("Contents/Resources/DeviceIcons")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            .write(to: resources.appendingPathComponent(AppIconImages.fileName(for: .studio, dark: true)))
        let bundle = try XCTUnwrap(Bundle(url: dir))
        XCTAssertNotNil(AppIconImages.image(for: .studio, dark: true, bundle: bundle))
        XCTAssertNil(AppIconImages.image(for: .studio, dark: false, bundle: bundle))
        XCTAssertNil(AppIconImages.image(for: .mini, dark: true, bundle: bundle))
    }

    func testRepoHasALightAndDarkAppIconPerMac() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for kind in MacKind.allCases {
            for dark in [false, true] {
                let url = root.appendingPathComponent("Resources/DeviceIcons/\(AppIconImages.fileName(for: kind, dark: dark))")
                let image = try XCTUnwrap(NSImage(contentsOf: url), "\(url.lastPathComponent) missing: run tools/make-icon.swift")
                let rep = try XCTUnwrap(image.representations.first)
                XCTAssertEqual(rep.pixelsWide, 512)
            }
            let old = root.appendingPathComponent("Resources/DeviceIcons/AppIcon-\(kind.rawValue).png")
            XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "\(old.lastPathComponent) is the old artwork")
        }
    }
}

@MainActor
final class DeviceIconDrawingTests: XCTestCase {
    let light = NSAppearance(named: .aqua)!

    static let faces: [(String, MiniFace)] = [
        ("normal", MiniMood.normal.params), ("warning", MiniMood.warning.params),
        ("critical", MiniMood.critical.params), ("happy", MiniMood.happy.params),
        ("critical+clean", MiniFaceKey(.critical, clean: true).params),
        ("warning+clean", MiniFaceKey(.warning, clean: true).params),
    ]
    static let stages: [(MiniIconFrame.Stage, [Double])] = [
        (.idle, [0]), (.starting, [0.2, 0.5]), (.cleaning, [0.1, 0.52, 1.2]),
        (.finishing, [0.2, 0.86, 2.0]), (.stopping, [0.3, 0.8]), (.failing, [0.4, 1.1]),
    ]

    func testEveryMacDrawsEveryMoodAndStage() throws {
        let g = MiniGestures.mockup(time: 1.1)
        for device in MacKind.allCases {
            for (name, face) in Self.faces {
                for (stage, tss) in Self.stages {
                    for ts in tss {
                        for (fromError, dusty) in [(false, false), (true, false), (false, true)] {
                            let frame = MiniIconFrame(face: face, stage: stage, ts: ts, fromError: fromError,
                                                      cleanT: 1.3, dusty: dusty, gestures: g)
                            let image = MiniIconRenderer.image(frame, device: device, appearance: light)
                            XCTAssertEqual(image.size, NSSize(width: 22, height: 18))
                            let pixels = try opaquePixels(image)
                            XCTAssertGreaterThan(pixels, 60, "\(device) \(name) \(stage) \(ts) drew nothing")
                        }
                    }
                }
            }
        }
    }

    func testTheMacStaysInsideTheCanvasSideways() {
        for device in MacKind.allCases {
            for (_, face) in Self.faces {
                for (stage, tss) in Self.stages {
                    for ts in tss {
                        let frame = MiniIconFrame(face: face, stage: stage, ts: ts)
                        guard case .fill(let body, _, _) = MiniIconDrawing.items(for: frame, device: device)[0] else {
                            return XCTFail("the body comes first")
                        }
                        let box = body.boundingBoxOfPath
                        XCTAssertGreaterThanOrEqual(box.minX, 0, "\(device)")
                        XCTAssertLessThanOrEqual(box.maxX, 22, "\(device)")
                        XCTAssertLessThanOrEqual(box.maxY, 18, "\(device)")
                    }
                }
            }
        }
    }

    func testTheMiniIsTheDefaultAndUnchanged() {
        let frames = [MiniIconFrame(face: .zero), MiniIconFrame(face: MiniMood.critical.params, stage: .cleaning, ts: 0.52),
                      MiniIconFrame(face: MiniMood.happy.params, stage: .finishing, ts: 0.86, gestures: .mockup(time: 1.1))]
        for frame in frames {
            XCTAssertEqual(paths(MiniIconDrawing.items(for: frame)), paths(MiniIconDrawing.items(for: frame, device: .mini)))
        }
        // The original geometry: a 16 × 5 box from x 3, centred on y 9, stroked 1.3 wide.
        guard case .fill(let body, _, _) = MiniIconDrawing.items(for: MiniIconFrame(face: .zero))[0] else { return XCTFail() }
        let box = body.boundingBoxOfPath
        XCTAssertEqual(box.minX, 2.35, accuracy: 0.01)
        XCTAssertEqual(box.maxX, 19.65, accuracy: 0.01)
        XCTAssertEqual(box.minY, 5.85, accuracy: 0.01)
        XCTAssertEqual(box.maxY, 12.15, accuracy: 0.01)
    }

    func testEachMacLooksDifferent() {
        let frame = MiniIconFrame(face: .zero)
        let all = MacKind.allCases.map { paths(MiniIconDrawing.items(for: frame, device: $0)) }
        XCTAssertEqual(Set(all.map { $0.map(\.boundingBoxOfPath.debugDescription).joined() }).count, MacKind.allCases.count)
    }

    func testTemplateRulesHoldForEveryMac() {
        for device in MacKind.allCases {
            func template(_ f: MiniIconFrame) -> Bool { MiniIconRenderer.image(f, device: device, appearance: light).isTemplate }
            XCTAssertTrue(template(MiniIconFrame(face: .zero)), "\(device)")
            XCTAssertTrue(template(MiniIconFrame(face: MiniMood.happy.params, stage: .finishing, ts: 0.86)), "\(device)")
            XCTAssertFalse(template(MiniIconFrame(face: MiniMood.warning.params)), "\(device)")
            XCTAssertFalse(template(MiniIconFrame(face: .zero, dusty: true)), "\(device)")
        }
    }

    // MARK: Helpers

    private func paths(_ items: [MiniIconDrawing.Item]) -> [CGPath] {
        items.flatMap { item -> [CGPath] in
            switch item {
            case .fill(let p, _, _): [p]
            case .group(_, let children): paths(children)
            }
        }
    }

    private func opaquePixels(_ image: NSImage) throws -> Int {
        let w = 44, h = 36
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        var count = 0
        for y in 0..<h { for x in 0..<w where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { count += 1 } }
        return count
    }
}
