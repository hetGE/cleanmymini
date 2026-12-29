import AppKit
import CleanCore
import CleanUI

/// Dry run `--window-cycle-check [a,b,c,d,e,f]` (1.1.2): opens and closes the app's windows through
/// the code paths a user's clicks take (the menu bar item's action, the popover's Settings, Review…
/// and log buttons, the window's close button) and, after every step, prints where things stand:
/// activation policy, whether the app is active and which app is frontmost, and for each window
/// whether it is visible, key, minimised, on the active Space, on screen by the window server's list
/// and under another app's window. One `window-cycle: PASS|FAIL` line per step, a summary, and the
/// process exits 1 when a step failed (0 otherwise).
///
/// Sequences: a) Settings open/close ×4 with 0.2, 1 and 3 s pauses; b) a dry-run clean, then the
/// log and Review… from the popover, closed and opened again; c) the log and Settings open
/// together, closed in each order, reopened; d) a) and c) with Finder made frontmost before every
/// click; e) a minimised window, and a window left open while another app is in front, asked for
/// again; f) only checks the What's New window that `--whats-new` opens at launch (run the app
/// in the background to see an update's relaunch); g) waits for another app to be in front (start
/// one full screen first), then opens Settings and the log over it. "all" runs a to e.
@MainActor
final class WindowCycleCheck {
    typealias Kind = AppWindows.Kind

    private let menuBar: MenuBarController
    private let trace: (String) -> Void
    /// Starts a dry-run clean and returns what tells when it has finished.
    private let startClean: () -> (() -> Bool)
    private var cleanDone: () -> Bool = { true }
    private let sequences: Set<String>
    private var steps: [Step] = []
    private var passed = 0
    private var failed: [String] = []
    /// The app that was in front when the check started (the Terminal it was run from).
    private let startApp: NSRunningApplication?

    /// What must hold once a step has settled.
    enum Expect {
        /// The popover is shown.
        case popover
        /// Asked for: visible on this Space, on screen, nothing of another app over it, key, app active.
        case front(Kind)
        /// Visible and on top of other apps' windows (keyboard focus is not required).
        case onTop(Kind)
        /// Still visible (another window is in front of it).
        case visible(Kind)
        case closed(Kind)
        case miniaturized(Kind)
        /// The Dock icon follows the open windows (`DockDecision`).
        case policyFollowsWindows
        /// Another app is frontmost.
        case otherAppFront
    }

    struct Step {
        var sequence: String
        var name: String
        var settle: Double
        var action: () -> Void
        var expect: [Expect]
        /// Waits (up to `settle`) until this is true before checking.
        var until: (() -> Bool)? = nil
    }

    init(menuBar: MenuBarController, sequences: Set<String>, startClean: @escaping () -> (() -> Bool),
         trace: @escaping (String) -> Void) {
        self.menuBar = menuBar
        self.sequences = sequences
        self.startClean = startClean
        self.trace = trace
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        // Not this app (What's New may have brought it forward at launch): Finder then.
        startApp = front?.processIdentifier == me
            ? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first : front
    }

    /// "a,b,c" or "all" (also an empty value): the sequences to run.
    nonisolated static func sequences(_ raw: String?) -> Set<String> {
        let all: Set<String> = ["a", "b", "c", "d", "e"]
        guard let raw, !raw.hasPrefix("--") else { return all }
        let picked = Set(raw.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        if picked.contains("all") || picked.isEmpty { return all }
        return picked
    }

    func run() {
        let windows = menuBar.windows
        trace("window-cycle: start (sequences \(sequences.sorted().joined(separator: ",")), front app \(startApp?.localizedName ?? "this app"), show in \(menuBar.preferences.visibility.rawValue))")

        if sequences.contains("f") {
            add("f", "What's New at launch", settle: 6, until: { windows.isVisible(.whatsNew) }, {}, [.onTop(.whatsNew)])
            add("f", "What's New, a moment later", settle: 1.5, {}, [.onTop(.whatsNew)])
            add("f", "close What's New", settle: 0.6, { windows.window(.whatsNew)?.performClose(nil) }, [.closed(.whatsNew), .policyFollowsWindows])
        }
        if sequences.contains("a") {
            for pause in [0.2, 1.0, 3.0] {
                for i in 1...4 { cycle("a", "pause \(pause)s #\(i)", .settings, button: .settings, pause: pause) }
            }
        }
        if sequences.contains("b") {
            add("b", "dry-run clean of the Trash", settle: 60, until: { [weak self] in self?.cleanDone() ?? true },
                { [weak self] in if let self { self.cleanDone = self.startClean() } }, [])
            add("b", "settle after the clean", settle: 1.5, {}, [])
            add("b", "close what the clean opened", settle: 0.6, { Self.closeAll(windows) }, [.policyFollowsWindows])
            cycle("b", "log of Trash", .log, button: .log(.trash), pause: 0.6)
            cycle("b", "Review…", .settings, button: .review, pause: 0.6)
            cycle("b", "log of Trash again", .log, button: .log(.trash), pause: 0.6)
            cycle("b", "log box (current run)", .log, button: .log(nil), pause: 0.6)
            cycle("b", "Review… again", .settings, button: .review, pause: 0.6)
        }
        if sequences.contains("c") { both("c", finder: false) }
        if sequences.contains("d") {
            for pause in [0.2, 1.0, 3.0] { cycle("d", "pause \(pause)s", .settings, button: .settings, pause: pause, finder: true) }
            cycle("d", "log", .log, button: .log(.trash), pause: 1, finder: true)
            both("d", finder: true)
        }
        if sequences.contains("e") {
            for (kind, button) in [(Kind.settings, MenuBarController.PopoverButton.settings), (.log, .log(.trash))] {
                open("e", "\(kind.rawValue)", kind, button: button)
                add("e", "minimise \(kind.rawValue)", settle: 1.2, { windows.window(kind)?.miniaturize(nil) }, [.miniaturized(kind), .policyFollowsWindows])
                open("e", "\(kind.rawValue) while minimised", kind, button: button)
                add("e", "front app comes forward over \(kind.rawValue)", settle: 0.8, { [weak self] in self?.activateOther(self?.startApp) }, [.otherAppFront, .visible(kind)])
                open("e", "\(kind.rawValue) left open behind another app", kind, button: button)
                add("e", "close \(kind.rawValue)", settle: 0.6, { windows.window(kind)?.performClose(nil) }, [.closed(kind), .policyFollowsWindows])
            }
        }
        if sequences.contains("g") {
            // Another app full screen on a Space of its own (start one first, e.g. a test window).
            add("g", "another app in front", settle: 10, until: {
                NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier
            }, {}, [.otherAppFront])
            add("g", "settle", settle: 2, {}, [])
            cycle("g", "Settings over a full-screen app", .settings, button: .settings, pause: 1)
            cycle("g", "log over a full-screen app", .log, button: .log(.trash), pause: 1)
            open("g", "Settings again", .settings, button: .settings)
            open("g", "log over Settings", .log, button: .log(nil))
            add("g", "close both", settle: 1, { Self.closeAll(windows) }, [.closed(.settings), .closed(.log), .policyFollowsWindows])
        }
        add("end", "done", settle: 0.2, {}, [])
        next(0)
    }

    // MARK: Building blocks

    private func add(_ sequence: String, _ name: String, settle: Double, until: (() -> Bool)? = nil,
                     _ action: @escaping () -> Void, _ expect: [Expect]) {
        steps.append(Step(sequence: sequence, name: name, settle: settle, action: action, expect: expect, until: until))
    }

    /// A click on the menu bar item (Finder in front first, if asked), then the popover's button.
    private func open(_ sequence: String, _ name: String, _ kind: Kind, button: MenuBarController.PopoverButton, finder: Bool = false) {
        if finder {
            add(sequence, "\(name): Finder comes forward", settle: 0.8, { [weak self] in
                self?.activateOther(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
            }, [.otherAppFront])
        }
        add(sequence, "\(name): click menu bar item", settle: 0.4, { [menuBar] in
            if menuBar.isPopoverShown { menuBar.closePopover() }
            menuBar.clickStatusItem()
        }, [.popover])
        add(sequence, "\(name): press button", settle: 0.7, { [menuBar, trace] in
            if !menuBar.pressPopoverButton(button) { trace("window-cycle: no popover to press the button in") }
        }, [.front(kind)])
    }

    /// Open through the popover, then the close button, then `pause` before the next step.
    private func cycle(_ sequence: String, _ name: String, _ kind: Kind, button: MenuBarController.PopoverButton,
                       pause: Double, finder: Bool = false) {
        open(sequence, name, kind, button: button, finder: finder)
        add(sequence, "\(name): close", settle: pause, { [menuBar] in menuBar.windows.window(kind)?.performClose(nil) },
            [.closed(kind), .policyFollowsWindows])
    }

    /// Log and Settings open together, closed in each order, each reopened.
    private func both(_ s: String, finder: Bool) {
        let w = menuBar.windows
        open(s, "log", .log, button: .log(.trash), finder: finder)
        open(s, "Settings over the log", .settings, button: .settings, finder: finder)
        add(s, "close Settings (log stays)", settle: 0.6, { w.window(.settings)?.performClose(nil) }, [.closed(.settings), .visible(.log), .policyFollowsWindows])
        add(s, "close log", settle: 0.6, { w.window(.log)?.performClose(nil) }, [.closed(.log), .policyFollowsWindows])
        open(s, "log again", .log, button: .log(nil), finder: finder)
        open(s, "Settings over the log again", .settings, button: .settings, finder: finder)
        add(s, "close log first (Settings stays)", settle: 0.6, { w.window(.log)?.performClose(nil) }, [.closed(.log), .visible(.settings), .policyFollowsWindows])
        open(s, "log while Settings is open", .log, button: .log(.trash), finder: finder)
        add(s, "close log", settle: 0.6, { w.window(.log)?.performClose(nil) }, [.closed(.log), .visible(.settings)])
        add(s, "close Settings", settle: 0.6, { w.window(.settings)?.performClose(nil) }, [.closed(.settings), .policyFollowsWindows])
        cycle(s, "Settings alone", .settings, button: .settings, pause: 0.6, finder: finder)
        cycle(s, "log alone", .log, button: .log(.trash), pause: 0.6, finder: finder)
    }

    private static func closeAll(_ windows: AppWindows) {
        for kind in Kind.allCases where windows.isVisible(kind) { windows.window(kind)?.performClose(nil) }
    }

    /// Makes `app` the active app the way a click in it would (this app yields first).
    private func activateOther(_ app: NSRunningApplication?) {
        guard let app else { return trace("window-cycle: no other app to bring forward") }
        NSApp.yieldActivation(to: app)
        if !app.activate(from: .current, options: []) { app.activate() }
    }

    // MARK: Running

    private func next(_ i: Int) {
        guard i < steps.count else { return finish() }
        let step = steps[i]
        step.action()
        let started = Date()
        func settle() {
            let waited = Date().timeIntervalSince(started)
            if let until = step.until, !until(), waited < step.settle {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { settle() } }
                return
            }
            if step.until == nil, waited < step.settle {
                DispatchQueue.main.asyncAfter(deadline: .now() + (step.settle - waited)) { MainActor.assumeIsolated { settle() } }
                return
            }
            verdict(step)
            next(i + 1)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { settle() } }
    }

    private func verdict(_ step: Step) {
        var wrong: [String] = []
        let windows = menuBar.windows
        for e in step.expect {
            switch e {
            case .popover:
                if !menuBar.isPopoverShown { wrong.append("popover not shown") }
            case .front(let kind), .onTop(let kind):
                guard let window = windows.window(kind) else { wrong.append("\(kind.rawValue) has no window"); continue }
                let byItself: Bool = { if case .onTop = e { return true } else { return false } }()
                let problems = WindowPresence.problems(WindowPresence.read(window), byItself: byItself)
                if !problems.isEmpty { wrong.append("\(kind.rawValue): \(problems.map(\.rawValue).joined(separator: ", "))") }
            case .visible(let kind):
                guard let window = windows.window(kind), window.isVisible, !window.isMiniaturized,
                      !WindowPresence.isCollapsed(window.frame.size),
                      WindowStack.current(window).onScreen else { wrong.append("\(kind.rawValue) not visible"); continue }
            case .closed(let kind):
                if windows.isVisible(kind) { wrong.append("\(kind.rawValue) still visible") }
            case .miniaturized(let kind):
                if windows.window(kind)?.isMiniaturized != true { wrong.append("\(kind.rawValue) not minimised") }
            case .policyFollowsWindows:
                let open = Set(Kind.allCases.filter { kind in
                    guard let w = windows.window(kind) else { return false }
                    return w.isVisible || w.isMiniaturized
                }.map(\.rawValue))
                let wanted = DockDecision.activationPolicy(menuBar.preferences.visibility, openWindows: open)
                if NSApp.activationPolicy() != wanted { wrong.append("policy \(Self.name(NSApp.activationPolicy())), expected \(Self.name(wanted))") }
            case .otherAppFront:
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    wrong.append("this app is still frontmost")
                }
            }
        }
        let label = "\(step.sequence) \(step.name)"
        if wrong.isEmpty { passed += 1 } else { failed.append(label) }
        trace("window-cycle: \(wrong.isEmpty ? "PASS" : "FAIL") \(label)\(wrong.isEmpty ? "" : " [" + wrong.joined(separator: "; ") + "]") | \(snapshot())")
    }

    /// Policy, activity and every window that exists, in one line.
    private func snapshot() -> String {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        var parts = ["policy \(Self.name(NSApp.activationPolicy()))", "active \(NSApp.isActive ? "yes" : "no")",
                     "front \(front)", "popover \(menuBar.isPopoverShown ? "yes" : "no")"]
        for kind in Kind.allCases where kind != .permissions {
            guard let w = menuBar.windows.window(kind) else { continue }
            if !w.isVisible && !w.isMiniaturized { parts.append("\(kind.rawValue) closed"); continue }
            let stack = WindowStack.current(w)
            parts.append("\(kind.rawValue) \(Int(w.frame.width))×\(Int(w.frame.height)) visible \(w.isVisible ? "y" : "n") key \(w.isKeyWindow ? "y" : "n") mini \(w.isMiniaturized ? "y" : "n") space \(w.isOnActiveSpace ? "y" : "n") screen \(stack.onScreen ? "\(Int(stack.bounds.width))×\(Int(stack.bounds.height))" : "n") under \(stack.coveredBy.isEmpty ? "-" : stack.coveredBy.joined(separator: "+"))")
        }
        return parts.joined(separator: ", ")
    }

    private static func name(_ policy: NSApplication.ActivationPolicy) -> String {
        switch policy {
        case .regular: "regular"
        case .accessory: "accessory"
        case .prohibited: "prohibited"
        @unknown default: "?"
        }
    }

    private func finish() {
        trace("window-cycle: summary \(passed) passed, \(failed.count) failed\(failed.isEmpty ? "" : ": " + failed.joined(separator: " | "))")
        let code: Int32 = failed.isEmpty ? 0 : 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(code) }
    }
}
