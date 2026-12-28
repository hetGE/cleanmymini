import SwiftUI
import AppKit
import CleanCore

private struct UpdateActionsKey: EnvironmentKey {
    static let defaultValue: (any UpdateActions)? = nil
}

extension EnvironmentValues {
    /// The app's updater (nil in tests and previews: the buttons do nothing).
    public var updateActions: (any UpdateActions)? {
        get { self[UpdateActionsKey.self] }
        set { self[UpdateActionsKey.self] = newValue }
    }
}

// MARK: - Settings › Updates

struct UpdatesPane: View {
    let state: AppState
    let actions: any AppActions
    @Environment(\.updateActions) private var updates

    private var status: UpdateStatus { state.update }

    var body: some View {
        Form {
            Section {
                SettingToggle(id: .checkForUpdates, isOn: settingBinding(state, actions, \.checkForUpdates))
                SettingRow(.updateStatus) {
                    LabeledContent {
                        Button("Check Now") { updates?.checkForUpdates() }
                            .disabled(status.check == .checking || status.isInstalling)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(UpdateTexts.statusLine(status))
                                .foregroundStyle(statusColor)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(UpdateTexts.lastChecked(status.lastChecked, now: state.now()))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let offer = status.offer {
                Section {
                    SettingRow(.updateOffer) { OfferBox(offer: offer, status: status, updates: updates, busy: busy) }
                } header: {
                    Text("CleanMyMini \(offer.shortVersion)")
                }
            }
            Section {
                SettingRow(.whatsNew) {
                    LabeledContent {
                        Button("Show…") { updates?.showWhatsNew() }
                            .disabled(state.whatsNew == nil)
                    } label: {
                        SettingLabel(.whatsNew, extraDetail: state.whatsNew.map { "Version \(UpdateTexts.short($0.version))." })
                    }
                }
            } footer: {
                FormFooter(UpdateTexts.verificationFooter)
            }
        }
        .settingsFormStyle()
    }

    /// Cleaning, asking or previewing: Update waits.
    private var busy: Bool {
        switch state.phase {
        case .cleaning, .asking: true
        default: state.previewInProgress
        }
    }

    private var statusColor: Color {
        switch status.check {
        case .available: .accentColor
        case .couldNotCheck: .orange
        default: .primary
        }
    }
}

/// The offered version: its notes (the first few), the buttons or the progress, and why it can
/// only open the release page when that is so.
struct OfferBox: View {
    let offer: UpdateOfferInfo
    let status: UpdateStatus
    let updates: (any UpdateActions)?
    var busy = false
    /// Notes shown before "More on the release page" (no pane may scroll).
    static let maxNotes = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(offer.notes.prefix(Self.maxNotes).enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        Text(Self.inline(item))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }
                if offer.notes.count > Self.maxNotes {
                    Text("And \(offer.notes.count - Self.maxNotes) more on the release page.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if offer.notes.isEmpty {
                    Text("See the release page for what is new.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            switch status.install {
            case .working(let step, let fraction):
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(step + "…").font(.caption).foregroundStyle(.secondary)
                }
            case .relaunching:
                Text("Restarting CleanMyMini…").font(.callout).foregroundStyle(.secondary)
            case .failed:
                Label(UpdateTexts.panelLine(status) ?? "", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                buttons
            case .idle:
                if let why = status.oneClickUnavailable {
                    Text("\(why) Download it from the release page.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buttons
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            if status.oneClickUnavailable == nil, !isFailedVerification {
                Button(UpdateTexts.updateButton) { updates?.installUpdate() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
                    .help(busy ? "Available once the clean or preview has finished" : "Download, verify and install, then restart CleanMyMini")
            }
            Button(UpdateTexts.releasePageButton) { updates?.openReleasePage() }
            Spacer(minLength: 8)
            Button(UpdateTexts.laterButton) { updates?.remindLater() }
                .disabled(laterHidden)
            Button(status.skipped ? "Skipped" : UpdateTexts.skipButton) { updates?.skipUpdate() }
                .disabled(status.skipped)
        }
        .controlSize(.small)
    }

    private var isFailedVerification: Bool {
        if case .failed(_, true) = status.install { return true }
        return false
    }

    private var laterHidden: Bool { status.skipped }

    /// `code`, **bold** and links of a notes line, as SwiftUI shows inline markdown.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

// MARK: - Panel line

/// The panel's calm line about an update: the offer with Update… (opens Settings › Updates) and
/// a dismiss (Later); the progress of an update; or why it failed, with the release page.
struct UpdatePanelLine: View {
    let status: UpdateStatus
    let updates: (any UpdateActions)?
    let openUpdates: () -> Void

    var body: some View {
        if let text = UpdateTexts.panelLine(status) {
            Notice(systemImage: symbol, tint: tint, text: text) {
                switch status.install {
                case .idle:
                    HStack(spacing: 4) {
                        Button("Update…") { openUpdates() }
                            .controlSize(.small)
                            .fixedSize()
                        Button {
                            updates?.remindLater()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Later")
                        .accessibilityLabel("Later")
                    }
                case .failed:
                    HStack(spacing: 4) {
                        Button(UpdateTexts.releasePageButton) { updates?.openReleasePage() }
                            .controlSize(.small)
                            .fixedSize()
                        Button {
                            updates?.remindLater()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Later")
                        .accessibilityLabel("Later")
                    }
                case .working, .relaunching:
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private var symbol: String {
        if case .failed = status.install { return "exclamationmark.triangle" }
        return "arrow.down.circle"
    }

    private var tint: Color {
        if case .failed = status.install { return .orange }
        return .blue
    }
}

// MARK: - What's new

/// The window shown once after an update (and from Settings › Updates).
public struct WhatsNewView: View {
    let whatsNew: WhatsNew
    let icon: NSImage?
    let close: () -> Void
    public static let windowSize = CGSize(width: 480, height: 520)

    public init(whatsNew: WhatsNew, icon: NSImage?, close: @escaping () -> Void) {
        self.whatsNew = whatsNew
        self.icon = icon
        self.close = close
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: icon ?? NSApp?.applicationIconImage ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(UpdateTexts.whatsNewTitle(whatsNew))
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    if !whatsNew.title.isEmpty {
                        Text(whatsNew.title).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(whatsNew.items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.callout)
                                .accessibilityHidden(true)
                            Text(OfferBox.inline(item))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack {
                Spacer()
                Button("Continue") { close() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .onExitCommand { close() }      // Escape closes it, as Continue does (0.9)
    }
}
