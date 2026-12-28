import SwiftUI
import AppKit
import CleanCore

/// Read-only view of what a built-in step runs: a short summary, the exact command line, and the
/// embedded script (for Mole, the fixed command and how the Trash is protected). Monospaced and
/// selectable, with a Copy button; nothing can be edited.
struct ScriptViewer: View {
    let script: CleanerScript
    let done: () -> Void

    static let size = CGSize(width: 640, height: 440)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: CleanerRow<EmptyView>.icon(script.cleaner))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(Texts.scriptTitle(script.cleaner))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(Texts.scriptReadOnly)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
            }
            Text(script.summary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(Texts.scriptCommandHeading)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(script.command)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(0.6)))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(Texts.scriptTextHeading(script))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView([.vertical, .horizontal]) {
                    Text(script.text)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            }
            .frame(maxHeight: .infinity)
            HStack {
                Spacer()
                Button {
                    LogWindowView.copy(Self.copyText(script))
                } label: {
                    Label(Texts.copyLog, systemImage: "doc.on.doc")
                }
                .help(Texts.scriptCopyHelp)
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: Self.size.width, height: Self.size.height)
    }

    /// What Copy puts on the clipboard: the script itself, or for Mole the command and notes.
    static func copyText(_ s: CleanerScript) -> String {
        s.fileName != nil ? s.text : "\(s.command)\n\n\(s.text)"
    }
}
