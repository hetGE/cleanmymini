import XCTest
import AppKit
import SwiftUI
import CleanCore
@testable import CleanUI

/// 1.1.1: the "Update available" window, the menu bar marker, the panel line and the notification click.
@MainActor
final class UpdateWindowTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func offer(_ change: (inout UpdateStatus) -> Void = { _ in }) -> UpdateStatus {
        var u = PreviewFixtures.sampleUpdate()
        change(&u)
        return u
    }

    private func decide(_ status: UpdateStatus, shown: String? = nil, busy: Bool = false, welcome: Bool = false,
                        whatsNew: Bool = false, panel: Bool = false, window: Bool = false) -> UpdateWindowRules.Decision {
        UpdateWindowRules.decide(.init(status: status, shownThisLaunch: shown, busy: busy, welcomeOpen: welcome,
                                       whatsNewOpen: whatsNew, panelOpen: panel, windowOpen: window), now: now)
    }

    func testOpensByItselfForAStandingOffer() {
        XCTAssertEqual(decide(offer()), .open)
        XCTAssertEqual(decide(UpdateStatus()), .no, "no offer")
    }

    func testNeverForASkippedOrPutOffOffer() {
        XCTAssertEqual(decide(offer { $0.skipped = true }), .no)
        XCTAssertEqual(decide(offer { $0.laterUntil = now.addingTimeInterval(3600) }), .no)
        XCTAssertEqual(decide(offer { $0.laterUntil = now.addingTimeInterval(-1) }), .open, "a Later that has run out")
    }

    func testAtMostOncePerLaunchForAVersion() {
        XCTAssertEqual(decide(offer(), shown: "0.9.0"), .no)
        XCTAssertEqual(decide(offer(), shown: "0.8.5"), .open, "a newer offer found later is news again")
        XCTAssertEqual(decide(offer(), window: true), .no, "already open")
    }

    func testWaitsWhileBusyOrAnotherWindowHasItsTurn() {
        XCTAssertEqual(decide(offer(), busy: true), .wait)
        XCTAssertEqual(decide(offer(), welcome: true), .wait)
        XCTAssertEqual(decide(offer(), whatsNew: true), .wait)
        XCTAssertEqual(decide(offer(), panel: true), .wait)
        // A reason not to open at all wins over waiting.
        XCTAssertEqual(decide(offer { $0.skipped = true }, busy: true, welcome: true), .no)
    }

    func testNotDuringAnUpdate() {
        XCTAssertEqual(decide(offer { $0.install = .working(step: "Downloading", fraction: 0.1) }), .no)
        XCTAssertEqual(decide(offer { $0.install = .failed("x", notVerified: true) }), .no)
    }

    func testCloseButtonIsNotNowForThisLaunchOnly() {
        let close = UpdateWindowRules.closeButton
        XCTAssertFalse(close.putsOff, "nothing is stored, unlike Later")
        XCTAssertFalse(close.reopensThisLaunch)
        XCTAssertTrue(close.reopensNextLaunch)
        XCTAssertTrue(close.keepsMarker)
        // After closing, the launch has had its window: it stays closed while the offer still stands.
        let u = offer()
        XCTAssertEqual(decide(u, shown: u.offer!.version), .no)
        XCTAssertTrue(u.showsMenuBarMarker(now: now))
    }

    func testMarkerVisibility() {
        XCTAssertTrue(offer().showsMenuBarMarker(now: now))
        XCTAssertFalse(UpdateStatus().showsMenuBarMarker(now: now))
        XCTAssertFalse(offer { $0.skipped = true }.showsMenuBarMarker(now: now), "Skip")
        XCTAssertFalse(offer { $0.laterUntil = now.addingTimeInterval(60) }.showsMenuBarMarker(now: now), "Later")
        XCTAssertTrue(offer { $0.laterUntil = now.addingTimeInterval(-60) }.showsMenuBarMarker(now: now))
        XCTAssertFalse(offer { $0.install = .relaunching }.showsMenuBarMarker(now: now), "installed, restarting")
        XCTAssertTrue(offer { $0.install = .failed("x", notVerified: false) }.showsMenuBarMarker(now: now))
    }

    func testMarkerAccessibilityText() {
        let content = MenuBarLabel.Content(icon: MiniIconAnimator.Inputs(level: .normal), title: "42 GB")
        XCTAssertEqual(MenuBarLabel.accessibilityLabel(content, updateMarker: false), "42 GB free")
        XCTAssertEqual(MenuBarLabel.accessibilityLabel(content, updateMarker: true), "42 GB free. Update available")
    }

    /// The dot is drawn in every Mac and both palettes, inside the canvas, and leaves the image a
    /// template when the icon is one.
    func testMarkerDrawsInEveryMac() throws {
        let frame = MiniIconAnimator.still(MiniIconAnimator.Inputs(level: .normal))
        let c = MiniIconRenderer.markerCenter, r = MiniIconRenderer.markerRadius  // the dot; its clear ring may run off the edge
        XCTAssertGreaterThanOrEqual(c.x - r, 0)
        XCTAssertLessThanOrEqual(c.x + r, MiniIconDrawing.size.width)
        XCTAssertGreaterThanOrEqual(c.y - r, 0)
        for appearance in [NSAppearance(named: .aqua)!, NSAppearance(named: .darkAqua)!] {
            for device in MacKind.allCases {
                let plain = MiniIconRenderer.image(frame, device: device, appearance: appearance)
                let marked = MiniIconRenderer.image(frame, device: device, appearance: appearance, updateMarker: true)
                XCTAssertEqual(plain.isTemplate, marked.isTemplate, "\(device)")
                let a = try alpha(marked, at: c), b = try alpha(plain, at: c)
                XCTAssertGreaterThan(a, 0.9, "dot drawn for \(device)")
                _ = b
            }
        }
    }

    private func alpha(_ image: NSImage, at p: CGPoint) throws -> CGFloat {
        let scale: CGFloat = 4
        let size = MiniIconDrawing.size
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        // The image is drawn y-down (flipped); the bitmap's rows are top-down too.
        return rep.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))?.alphaComponent ?? 0
    }

    func testPanelLineAndWindowTexts() {
        var u = offer()
        XCTAssertEqual(UpdateTexts.panelLine(u), "CleanMyMini 0.9 is available.")
        XCTAssertEqual(UpdateTexts.windowTitle(u.offer!), "CleanMyMini 0.9 is available")
        XCTAssertEqual(UpdateTexts.youHave(u), "You have 0.8.")
        XCTAssertFalse(u.releasePageOnly)
        u.oneClickUnavailable = "This copy is not in the Applications folder."
        XCTAssertTrue(u.releasePageOnly, "a copy that cannot replace itself offers the release page")
        u.oneClickUnavailable = nil
        u.install = .failed("bad signature", notVerified: true)
        XCTAssertTrue(u.releasePageOnly, "a refused download offers the release page")
        u.install = .failed("offline", notVerified: false)
        XCTAssertFalse(u.releasePageOnly, "a network failure can be tried again")
    }

    func testNotificationClickOpensTheUpdateWindowForTheUpdateNotification() {
        XCTAssertEqual(UserNotifier.clickTarget(identifier: UserNotifier.updateID), .updateWindow)
        XCTAssertEqual(UserNotifier.clickTarget(identifier: UserNotifier.questionID), .mainInterface)
        XCTAssertEqual(UserNotifier.clickTarget(identifier: "cleaning"), .mainInterface)
    }

    func testUpdateWindowKind() {
        XCTAssertEqual(AppWindows.Kind(rawValue: "update"), .update)
        XCTAssertEqual(AppWindows.Kind.update.title, "Update Available")
    }

    func testUpdateWindowRendersEveryState() {
        let state = AppState()
        for status in [offer(), offer { $0.oneClickUnavailable = "This copy is a development build." },
                       offer { $0.install = .working(step: "Downloading", fraction: 0.4) },
                       offer { $0.install = .failed("The app is not signed by the developer (-67050).", notVerified: true) }] {
            state.update = status
            let view = UpdateWindowView(state: state, updates: nil, icon: nil, close: {})
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: UpdateWindowView.windowSize)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, UpdateWindowView.windowSize.width, accuracy: 1)
        }
    }
}
