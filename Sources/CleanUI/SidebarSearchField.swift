import SwiftUI
import AppKit

/// The search field at the top of the Settings sidebar: a native NSSearchField, so it looks like
/// the one in System Settings on every macOS version, takes focus on ⌘F (macOS 14 has no
/// programmatic focus for `.searchable`) and passes the arrow keys and Return to the sidebar.
struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    /// Changes when the field should take keyboard focus.
    var focusRequest: Int
    var onMove: (Int) -> Bool
    var onReturn: () -> Bool
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.focusRingType = .default
        field.controlSize = .large
        field.setAccessibilityLabel("Search settings")
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SidebarSearchField
        var lastFocusRequest: Int

        init(_ parent: SidebarSearchField) {
            self.parent = parent
            self.lastFocusRequest = parent.focusRequest
        }

        @objc func changed(_ sender: NSSearchField) {
            if parent.text != sender.stringValue { parent.text = sender.stringValue }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): return parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)): return parent.onMove(-1)
            case #selector(NSResponder.insertNewline(_:)): return parent.onReturn()
            case #selector(NSResponder.cancelOperation(_:)):
                guard !parent.text.isEmpty else { return false }
                parent.onCancel()
                return true
            default: return false
            }
        }
    }
}
