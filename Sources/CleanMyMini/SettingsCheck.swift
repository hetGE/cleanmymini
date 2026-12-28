import AppKit
import CleanCore
import CleanUI

/// Dry run `--settings-check`: with the Settings window open, measures every pane for scrolling,
/// then drives the sidebar search with synthesized key events (⌘F, typing, arrows, Return, Esc)
/// sent through `NSApp.sendEvent`, the way real keys arrive. Prints one line per check.
@MainActor
struct SettingsCheck {
    let windows: AppWindows
    let trace: (String) -> Void

    func run() {
        var steps: [() -> Void] = []
        var pending: [SettingsLayoutProbe.Measurement] = []
        let nav = windows.settingsNavigation
        let start = nav.pane
        for pane in SettingsPane.allCases {
            steps.append { nav.open(pane) }
            steps.append {
                guard let view = windows.settingsWindow?.contentView else { return trace("settings-check: no window") }
                pending = SettingsLayoutProbe.measure(view)
            }
            // Measured twice, a step apart, after a forced layout: the figures count only when both
            // agree, so a pane is never credited with another pane's height (0.9).
            steps.append {
                guard let view = windows.settingsWindow?.contentView else { return }
                let first = pending
                let again = SettingsLayoutProbe.measure(view)
                let stable = first.map(\.description) == again.map(\.description)
                let verdict = again.allSatisfy(\.fits) ? "fits" : (pane == .history ? "scrolls (a list, allowed)" : "SCROLLS")
                let spare = again.filter { $0.frame.minX > 0 }.map { "spare \(Int((-$0.overflow).rounded())) pt" }
                trace("settings-check: pane \(pane.rawValue) \(verdict)\(stable ? "" : " (UNSTABLE: first \(first.map(\.description).joined(separator: "; ")))"): "
                      + again.map(\.description).joined(separator: "; ") + (spare.isEmpty ? "" : " — " + spare.joined(separator: ", ")))
            }
        }
        steps.append { nav.open(.general) }
        steps.append { key("f", modifiers: .command) }
        steps.append {
            let responder = windows.settingsWindow?.firstResponder
            let inSearch = (responder as? NSTextView)?.delegate is NSSearchField
            trace("settings-check: ⌘F focuses search: \(inSearch ? "yes" : "NO (\(String(describing: responder)))")")
        }
        steps.append { "trash".forEach { key(String($0)) } }
        steps.append { trace("settings-check: typed, query \"\(nav.query)\", results \(nav.results.map(\.id.rawValue))") }
        steps.append { key(down: 125) }       // down arrow
        steps.append { trace("settings-check: down arrow selects \(nav.selectedResult?.rawValue ?? "nothing"), pane \(nav.pane.rawValue), highlight \(nav.highlighted?.rawValue ?? "none")") }
        steps.append { key(down: 36) }        // Return
        steps.append { trace("settings-check: Return opens pane \(nav.pane.rawValue), highlight \(nav.highlighted?.rawValue ?? "none")") }
        steps.append { key(down: 53) }        // Esc
        steps.append { trace("settings-check: Esc clears search: query \"\(nav.query)\", searching \(nav.isSearching)") }
        steps.append { key(down: 125) }
        steps.append { trace("settings-check: down arrow with empty search moves to pane \(nav.pane.rawValue)") }
        steps.append { key(down: 126) }       // up arrow
        steps.append { trace("settings-check: up arrow moves to pane \(nav.pane.rawValue)") }
        steps.append {
            let appMenu = NSApp.mainMenu?.items.first?.submenu
            let titles = appMenu?.items.map(\.title).filter { !$0.isEmpty } ?? []
            trace("settings-check: app menu items \(titles)")
            if let menu = appMenu, let i = menu.items.firstIndex(where: { $0.title.hasPrefix("About") }) {
                menu.performActionForItem(at: i)
            } else {
                trace("settings-check: no About item in the app menu")
            }
        }
        steps.append { trace("settings-check: About item opens pane \(nav.pane.rawValue)") }
        steps.append { nav.open(start); trace("settings-check: done") }

        // One step after another, each 0.6 s after the previous one ran (not on a fixed timetable:
        // a slow step must not let the next one overtake it).
        func next(_ i: Int) {
            guard i < steps.count else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated { steps[i](); next(i + 1) }
            }
        }
        next(0)
    }

    private func key(_ characters: String, modifiers: NSEvent.ModifierFlags = []) {
        let codes: [String: UInt16] = ["f": 3, "t": 17, "r": 15, "a": 0, "s": 1, "h": 4]
        send(characters: characters, code: codes[characters] ?? 0, modifiers: modifiers)
    }

    private func key(down code: UInt16) {
        let chars: [UInt16: String] = [
            125: String(UnicodeScalar(NSDownArrowFunctionKey)!),
            126: String(UnicodeScalar(NSUpArrowFunctionKey)!),
            36: "\r",
            53: "\u{1b}",
        ]
        let modifiers: NSEvent.ModifierFlags = code == 125 || code == 126 ? [.numericPad, .function] : []
        send(characters: chars[code] ?? "", code: code, modifiers: modifiers)
    }

    private func send(characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let window = windows.settingsWindow else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
        }
    }
}
