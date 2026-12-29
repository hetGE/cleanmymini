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
            UpdateInstallStatus(status: status)
            switch status.install {
            case .working, .relaunching: EmptyView()
            case .failed, .idle: buttons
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
            Button(UpdateTexts.showButton) { updates?.showUpdateWindow() }
                .help("Open the update window with all of this version’s notes")
            Spacer(minLength: 8)
            Button(UpdateTexts.laterButton) { updates?.remindLater() }
                .disabled(laterHidden)
            Button(status.skipped ? "Skipped" : UpdateTexts.skipButton) { updates?.skipUpdate() }
                .disabled(status.skipped)
        }
        .controlSize(.small)
    }

    private var isFailedVerification: Bool { status.failedVerification }

    private var laterHidden: Bool { status.skipped }

    /// `code`, **bold** and links of a notes line, as SwiftUI shows inline markdown.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// Where an update is: its progress, the restart, why it failed, or why this copy can only open
/// the release page. Shared by Settings › Updates and the update window (nothing when idle and
/// one-click works).
struct UpdateInstallStatus: View {
    let status: UpdateStatus

    var body: some View {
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
        case .idle:
            if let why = status.oneClickUnavailable {
                Text(UpdateTexts.releasePageOnly(why))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension UpdateStatus {
    /// The last update was refused by the checks: only the release page is offered.
    var failedVerification: Bool {
        if case .failed(_, true) = install { return true }
        return false
    }

    /// Update cannot run in one click here (this copy, or a refused download): the release page
    /// takes its place.
    var releasePageOnly: Bool { oneClickUnavailable != nil || failedVerification }
}

// MARK: - Panel line

/// The panel's line about an update, at the top of the panel: the offer with Update, Later and
/// Details… (the update window); the progress of an update; or why it failed, with the release
/// page.
struct UpdatePanelLine: View {
    let status: UpdateStatus
    let updates: (any UpdateActions)?
    /// Cleaning, asking or previewing: Update waits.
    var busy = false

    var body: some View {
        if let text = UpdateTexts.panelLine(status) {
            switch status.install {
            case .idle: offer(text)
            case .failed:
                Notice(systemImage: "exclamationmark.triangle", tint: .orange, text: text) {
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
                }
            case .working, .relaunching:
                Notice(systemImage: "arrow.down.circle", tint: .blue, text: text) {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    /// Two lines and a row of buttons in a tinted box, so it reads as news rather than a footnote.
    private func offer(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text)
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if !status.currentVersion.isEmpty {
                        Text(UpdateTexts.youHave(status))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(UpdateTexts.detailsButton) { updates?.showUpdateWindow() }
                Button(UpdateTexts.laterButton) { updates?.remindLater() }
                if status.releasePageOnly {
                    Button(UpdateTexts.releasePageButton) { updates?.openReleasePage() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(UpdateTexts.updateButton) { updates?.installUpdate() }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                        .help(busy ? "Available once the clean or preview has finished" : "Download, verify and install, then restart CleanMyMini")
                }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))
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
            ReleaseNoteList(items: whatsNew.items)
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

/// The notes of a version as a scrolling list of ticked lines (What's new and the update window).
struct ReleaseNoteList: View {
    let items: [String]
    var emptyText: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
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
                if items.isEmpty, let emptyText {
                    Text(emptyText).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

// MARK: - Update available

/// The "Update available" window (1.1.1): opens by itself when an offer is found and at launch
/// while it stands, and from the panel, Settings › Updates and the notification. Its buttons are
/// the same `UpdateActions` as Settings › Updates.
public struct UpdateWindowView: View {
    let state: AppState
    let updates: (any UpdateActions)?
    let icon: NSImage?
    let close: () -> Void
    public static let windowSize = CGSize(width: 480, height: 520)

    public init(state: AppState, updates: (any UpdateActions)?, icon: NSImage?, close: @escaping () -> Void) {
        self.state = state
        self.updates = updates
        self.icon = icon
        self.close = close
    }

    private var status: UpdateStatus { state.update }

    /// Cleaning, asking or previewing: Update waits.
    private var busy: Bool {
        switch state.phase {
        case .cleaning, .asking: true
        default: state.previewInProgress
        }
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
                    Text(status.offer.map(UpdateTexts.windowTitle) ?? UpdateTexts.statusLine(status))
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    if !status.currentVersion.isEmpty {
                        Text(UpdateTexts.youHave(status)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 14)
            ReleaseNoteList(items: status.offer?.notes ?? [], emptyText: "See the release page for what is new.")
            if showsStatus {
                UpdateInstallStatus(status: status)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
            }
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
    }

    private var showsStatus: Bool { status.install != .idle || status.oneClickUnavailable != nil }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 8) {
            if !status.releasePageOnly {
                Button(UpdateTexts.releasePageLink) { updates?.openReleasePage() }
                    .buttonStyle(.link)
                    .controlSize(.small)
                    .help("Open this version’s page on GitHub")
            }
            Spacer(minLength: 8)
            switch status.install {
            case .working, .relaunching:
                Button(UpdateTexts.hideButton) { close() }
                    .keyboardShortcut(.cancelAction)
            case .idle, .failed:
                if status.offer != nil, !status.skipped {
                    Button(UpdateTexts.skipButton) { updates?.skipUpdate(); close() }
                    Button(UpdateTexts.laterButton) { updates?.remindLater(); close() }
                        .keyboardShortcut(.cancelAction)
                    if status.releasePageOnly {
                        Button(UpdateTexts.releasePageButton) { updates?.openReleasePage() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button(UpdateTexts.updateButton) { updates?.installUpdate() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(busy)
                            .help(busy ? "Available once the clean or preview has finished" : "Download, verify and install, then restart CleanMyMini")
                    }
                } else {
                    Button("Close") { close() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}
