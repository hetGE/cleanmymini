import SwiftUI
import AppKit
import Observation
import CleanCore

/// Popover state that lasts for one opening. The menu bar controller keeps the popover's view
/// alive between openings and calls `popoverClosed()` when it closes.
@Observable
public final class PopoverUIState {
    /// The inline "Delete all OrbStack data?" confirmation is showing.
    public var confirmingOrb = false
    /// The tallest the panel may be: the screen's visible height under the menu bar (0.9). With
    /// more rows than fit, the cleaner rows scroll so the buttons below them stay on screen.
    public var maxHeight: CGFloat = .infinity
    /// The height the cleaner rows may take (set by the menu bar controller from `maxHeight`);
    /// nil: as tall as they are.
    public var rowsRoom: CGFloat? = nil
    public init(confirmingOrb: Bool = false) { self.confirmingOrb = confirmingOrb }
    public func popoverClosed() { confirmingOrb = false }
}

/// The menu bar popover. Layout follows `state.phase`: monitoring, asking, cleaning.
public struct PopoverView: View {
    let state: AppState
    let actions: any AppActions
    /// Called by the gear button. The scene injects one that opens the settings window.
    var openSettings: () -> Void
    /// Called by the permissions notice. The scene injects one that opens the permissions window.
    var openPermissions: () -> Void
    /// Opens Settings on a pane (the new-cleaners note).
    var openSettingsPane: (SettingsPane) -> Void
    /// Called by the log box's expand button (nil cleaner: follow the run) and the rows' log buttons.
    var openLog: (LogWindowRequest) -> Void
    /// Called by the power button. The app passes `NSApp.terminate(nil)`.
    var quit: () -> Void
    let ui: PopoverUIState
    /// The app's updater (0.8): the update line's buttons.
    var updates: (any UpdateActions)?

    public init(state: AppState, actions: any AppActions,
                openSettings: @escaping () -> Void = {},
                openPermissions: @escaping () -> Void = {},
                openSettingsPane: @escaping (SettingsPane) -> Void = { _ in },
                openLog: @escaping (LogWindowRequest) -> Void = { _ in },
                quit: @escaping () -> Void = {},
                ui: PopoverUIState = PopoverUIState(),
                updates: (any UpdateActions)? = nil) {
        self.state = state
        self.actions = actions
        self.openSettings = openSettings
        self.openPermissions = openPermissions
        self.openSettingsPane = openSettingsPane
        self.openLog = openLog
        self.quit = quit
        self.ui = ui
        self.updates = updates
    }

    /// `confirmingOrb` starts with the OrbStack confirmation shown (snapshots).
    init(state: AppState, actions: any AppActions, confirmingOrb: Bool) {
        self.init(state: state, actions: actions, ui: PopoverUIState(confirmingOrb: confirmingOrb))
    }

    private var mode: PopoverMode { PopoverMode.of(state.phase) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Rows to show: cleaners that cannot run here (Mole not installed) are hidden.
    private var visible: [CleanerID] { Texts.visibleCleaners(state.unavailable) }
    private var level: DiskLevel { DiskLevel.of(state.disk, settings: state.settings) }
    private var enabledVisible: [CleanerID] { visible.filter(state.settings.enabledCleaners.contains) }
    /// With many cleaners the rows drop their second line (it moves to the tooltip), so the panel
    /// stays usable on a small display.
    private var compact: Bool { visible.count > Self.compactAbove }
    static let compactAbove = 6
    /// Beyond this many rows the list scrolls inside a fixed height instead of growing off screen
    /// (the built-ins, Mole and five cleaners of your own still fit without scrolling).
    static let maxRows = 14
    /// Rows a scrolling list shows: the half row says there is more.
    static let scrollingRows: CGFloat = 13.5

    /// The rows' box height when they scroll, or nil when they show in full: beyond `maxRows`, or
    /// (0.9) when compact rows would need more than `room` (the screen's height allows).
    static func scrollHeight(rows: Int, room: CGFloat?) -> CGFloat? {
        let rowHeight = CleanerRow<EmptyView>.compactHeight + 1
        let byCount = scrollingRows * rowHeight
        if let room, rows > compactAbove, CGFloat(rows) * rowHeight > room + 0.5 {
            return min(byCount, max(4 * rowHeight, room))
        }
        return rows > maxRows ? byCount : nil
    }

    /// The rows' box height as shown (full or scrolling); compact rows only.
    static func rowsBoxHeight(rows: Int, room: CGFloat?) -> CGFloat {
        scrollHeight(rows: rows, room: room) ?? CGFloat(rows) * (CleanerRow<EmptyView>.compactHeight + 1)
    }

    /// The cleaner rows in their rounded box; with more than `maxRows` they scroll, following the
    /// running step during a clean.
    @ViewBuilder
    private func rowsBox<Row: View>(following current: CleanerID? = nil, @ViewBuilder row: @escaping (CleanerID) -> Row) -> some View {
        let ids = visible
        let rows = VStack(spacing: 0) {
            ForEach(ids) { id in
                row(id).id(id)
                if id != ids.last { Divider().padding(.leading, 30) }
            }
        }
        if let height = Self.scrollHeight(rows: ids.count, room: ui.rowsRoom) {
            ScrollViewReader { proxy in
                ScrollView {
                    rows
                }
                .scrollIndicators(.visible)
                .frame(height: height)
                .onChange(of: current) { _, id in
                    if let id { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(ids.count) cleaners")
        } else {
            rows.background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            switch state.phase {
            case .asking(let report): askingBody(report)
            case .cleaning: cleaningBody
            default: monitoringBody
            }
            Divider()
            footer
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(width: 340)
    }

    // MARK: Footer

    /// Gear (settings) at the left, power (quit) at the right; captions between them when monitoring.
    private var footer: some View {
        let quitControl = Texts.quitControl(state.phase)
        return HStack(spacing: 6) {
            FooterIconButton(systemImage: "gearshape", label: Texts.settingsHelp, help: Texts.settingsHelp, action: openSettings)
            Spacer(minLength: 0)
            if mode == .monitoring {
                Text(Texts.footerCaption(state.settings, history: state.history, scheduleNext: state.scheduleNext, now: state.now()))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            FooterIconButton(systemImage: "power", label: Texts.quitLabel, help: quitControl.help, action: quit)
                .keyboardShortcut("q", modifiers: .command)
                .disabled(!quitControl.enabled)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(state.disk.map { "\(Format.bytes($0.freeBytes)) free" } ?? "Reading disk…")
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    // Red while asking about low space; a scheduled clean's question is not an alarm.
                    .foregroundStyle(mode == .asking && state.askingFor != .scheduled ? Color.red : Color.primary)
                Spacer()
                if mode == .cleaning {
                    Text("+\(Format.bytes(state.freedThisRun)) so far")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.freedText)
                } else if let disk = state.disk {
                    Text("of \(Format.capacity(disk.totalBytes))")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            CapacityBar(fraction: Format.usedFraction(state.disk), color: level.color)
            if mode != .cleaning, let line = Texts.statusLine(state.activity) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    // MARK: Monitoring

    @ViewBuilder private var monitoringBody: some View {
        // First, so it is the first thing under the free space (1.1.1: it used to come after the
        // other notes, in their small print).
        if state.update.showsInPanel(now: state.now()) {
            UpdatePanelLine(status: state.update, updates: updates, busy: state.previewInProgress)
        }
        if let notice = Texts.permissionNotice(state.permissions,
                                               appleAIOn: state.settings.enabledCleaners.contains(.appleAI),
                                               trashOn: state.settings.enabledCleaners.contains(.trash) && state.unavailable[.trash] == nil) {
            Notice(systemImage: "lock.shield", tint: .orange, text: notice) {
                Button(Texts.permissionNoticeButton) { openPermissions() }
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        if let error = state.lastError {
            Notice(systemImage: "exclamationmark.octagon", tint: .red, text: error) { EmptyView() }
        }
        if !state.settings.cleaningReviewed {
            Notice(systemImage: "eye", tint: .blue,
                   text: state.settings.autoCleanEnabled ? Texts.firstPreviewNotice : Texts.firstPreviewNoticeManual) { EmptyView() }
        }
        let newCleaners = Texts.newCleanersToMention(state)
        if !newCleaners.isEmpty {
            Notice(systemImage: "sparkle", tint: .blue, text: Texts.newCleanersNote(newCleaners)) {
                HStack(spacing: 4) {
                    Button("Review…") {
                        openSettingsPane(newCleaners.contains { SettingsCatalog.pane(of: $0) == .developer } ? .developer : .cleaners)
                    }
                    .controlSize(.small)
                    .fixedSize()
                    Button {
                        var s = state.settings
                        s.newCleanersNotice = []
                        actions.updateSettings(s)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
            }
        }

        rowsBox { id in
            if id == .orbstack && ui.confirmingOrb {
                orbConfirmRow
            } else {
                monitoringRow(id)
            }
        }

        HStack(spacing: 8) {
            // No Return shortcut (0.9): the panel is key as soon as it opens, so a stray Return
            // would start a clean (an OrbStack full reset included).
            Button("Clean all now") { actions.cleanAllNow() }
                .buttonStyle(.borderedProminent)
                .disabled(state.previewInProgress)
            Button(state.previewInProgress ? Texts.previewingButton : Texts.previewButton) { actions.preview(nil) }
                .help(Texts.previewHelp)
                .disabled(state.previewInProgress || enabledVisible.isEmpty)
            Spacer()
        }

        // Free space over 8 weeks and what was freed (0.6): about 60 pt, so the panel with nine
        // cleaners stays well inside a 1280×720 display.
        if TrendBox.shows(state) {
            TrendBox(state: state)
        }

        if let line = Texts.phaseFooter(state.phase) {
            Text(line)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.orange)
        }
    }

    private func monitoringRow(_ id: CleanerID) -> some View {
        let enabled = state.settings.enabledCleaners.contains(id)
        let status = state.steps[id] ?? .idle
        let showResults = Texts.hasResults(state.steps)
        let shown = showResults ? status : .idle
        let lowerBound = Texts.estimateIsLowerBound(id)
        let toMole = shown == .idle && state.entirelyLeftToMole(id)
        let trailing = toMole ? RowTrailing(Texts.moleHandlesThis, .secondary)
            : Texts.rowTrailing(status: shown, estimate: state.estimates[id], mode: .monitoring,
                                estimateIsLowerBound: lowerBound)
        let hasLog = state.logs[id] != nil
        let help = Texts.rowHelp(shown) ?? (lowerBound && shown == .idle && state.estimates[id] != nil ? Texts.moleEstimateHelp : nil)
        return CleanerRow(id: id, trailing: enabled ? trailing : RowTrailing("off", .secondary),
                          help: enabled ? help : nil, subtitle: Texts.subtitle(id, state: state), compact: compact) {
            HStack(spacing: 2) {
                // The space is kept when there is no log, so rows line up.
                Button {
                    openLog(LogWindowRequest(cleaner: id))
                } label: {
                    Image(systemName: "doc.text")
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(Texts.showLastLogHelp)
                .accessibilityLabel("\(Texts.showLastLogHelp): \(id.title)")
                .opacity(hasLog ? 1 : 0)
                .disabled(!hasLog)
                .accessibilityHidden(!hasLog)
                Button {
                    actions.preview(id)
                } label: {
                    Image(systemName: "eye")
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(Texts.previewRowHelp(id))
                .accessibilityLabel(Texts.previewRowHelp(id))
                .disabled(!enabled || state.previewInProgress)
                Button {
                    // The first clean shows a preview instead, which is its own confirmation.
                    if id == .orbstack && state.settings.cleaningReviewed { ui.confirmingOrb = true } else { actions.runSingle(id) }
                } label: {
                    Image(systemName: "play.circle")
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Run \(id.title) now")
                .accessibilityLabel("Run \(id.title) now")
                .disabled(!enabled || state.previewInProgress)
            }
        }
        .opacity(enabled ? 1 : 0.45)
    }

    private var orbConfirmRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .frame(width: 20)
            Text(Texts.orbConfirmQuestion(state.settings.orbMode))
                .font(.callout.weight(.medium))
            Spacer()
            Button(Texts.orbConfirmButton(state.settings.orbMode), role: .destructive) {
                ui.confirmingOrb = false
                actions.runSingle(.orbstack)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
            Button("Cancel") { ui.confirmingOrb = false }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    // MARK: Asking

    @ViewBuilder private func askingBody(_ report: ActivityReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(Texts.bannerTitle(report, scheduled: state.askingFor == .scheduled), systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.warningText)
                .accessibilityAddTraits(.isHeader)
            ForEach(Texts.bannerLines(report, orbMode: state.settings.orbMode), id: \.self) { line in
                Text(line)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))

        rowsBox { id in
            let status = report.busy.contains(id) ? .held(report.reasons[id] ?? "") : (state.steps[id] ?? .idle)
            let enabled = state.settings.enabledCleaners.contains(id)
            // A command of your own left out of this (automatic) clean until it ran by hand.
            let byHandOnly = enabled && status == .idle && !(state.settings.custom(id)?.allowedInAutomaticCleaning ?? true)
            CleanerRow(id: id, trailing: byHandOnly ? RowTrailing(Texts.byHandOnly, .secondary)
                           : enabled || status != .idle
                           ? Texts.rowTrailing(status: status, estimate: state.estimates[id], mode: .asking)
                           : RowTrailing("off", .secondary),
                       subtitle: Texts.subtitle(id, state: state), compact: compact) {
                EmptyView()
            }
            .opacity(enabled || status != .idle ? 1 : 0.45)
        }

        HStack(spacing: 8) {
            Button("Clean everything") { actions.answer(.cleanEverything) }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .fixedSize()
            Button(Texts.skipLabel(report.busy)) { actions.answer(.skipBusy) }
                .lineLimit(1)
            Spacer(minLength: 0)
        }

        HStack(alignment: .center) {
            Text(Texts.askAgainFooter(state.settings))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Not now") { actions.answer(.notNow) }
                .keyboardShortcut(.cancelAction)
                .fixedSize()
        }
    }

    // MARK: Cleaning

    private var currentStep: CleanerID? {
        if case .cleaning(_, let current) = state.phase { return current }
        return nil
    }

    @ViewBuilder private var cleaningBody: some View {
        rowsBox(following: currentStep) { id in
            let status = state.steps[id] ?? .idle
            let pos = Texts.stepPosition(of: id, steps: state.steps)
            CleanerRow(id: id,
                       trailing: Texts.rowTrailing(status: status, estimate: state.estimates[id], mode: .cleaning,
                                                   stepNumber: pos.number, stepCount: pos.count),
                       running: status == .running,
                       subtitle: Texts.subtitle(id, state: state), compact: compact) { EmptyView() }
                .opacity(status == .idle ? 0.45 : 1)
        }

        LogBox(lines: state.logTail, onExpand: { openLog(LogWindowRequest()) })

        if state.stopRequested {
            Text("Stopping after this step…")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 3)
        } else {
            Button {
                actions.stopAfterCurrentStep()
            } label: {
                Text("Stop after this step").frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Pieces

/// Thin used-space bar.
struct CapacityBar: View {
    let fraction: Double
    let color: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 5)
        .accessibilityElement()
        .accessibilityLabel("Disk \(Int((fraction * 100).rounded())) percent used")
    }
}

/// One cleaner row: icon, title + subtitle, right-hand text, optional accessory.
struct CleanerRow<Accessory: View>: View {
    let id: CleanerID
    let trailing: RowTrailing
    var running: Bool = false
    /// Tooltip of the right-hand text (full failure or skip reason).
    var help: String? = nil
    /// The line under the title; nil = the cleaner's own subtitle.
    var subtitle: String? = nil
    /// One line per row: the subtitle becomes the title's tooltip.
    var compact: Bool = false
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: Self.icon(id))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(id.title).font(.callout.weight(.medium))
                    .help(compact ? (subtitle ?? id.subtitle) : "")
                if !compact {
                    Text(subtitle ?? id.subtitle).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            if running {
                ProgressView().controlSize(.small)
            }
            Text(trailing.text)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Self.color(trailing.style))
                .lineLimit(1)
                .fixedSize()
                .help(help ?? "")
            accessory()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, compact ? 0 : 7)
        .frame(height: compact ? Self.compactHeight : nil)
    }

    /// A one-line row's height (the scrolling list counts on it).
    static var compactHeight: CGFloat { 26 }

    static func icon(_ id: CleanerID) -> String {
        id.descriptor?.symbol ?? "gearshape"
    }

    static func color(_ style: RowTrailing.Style) -> Color {
        switch style {
        case .plain: .primary
        case .secondary: .secondary
        case .success: .freedText
        case .running: .accentColor
        case .warning: .warningText
        case .failure: .red
        }
    }
}

/// Borderless icon button used in the popover footer: 14 pt symbol, 24×24 hit area.
struct FooterIconButton: View {
    let systemImage: String
    let label: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(label)
    }
}

/// Compact notice with an optional button.
struct Notice<Trailing: View>: View {
    let systemImage: String
    let tint: Color
    let text: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(tint).accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.1)))
    }
}

/// Monospaced box showing the last 8 log lines, newest at the bottom.
/// It always shows the tail, so it "auto-scrolls" without a ScrollView (which also keeps it
/// renderable by ImageRenderer for snapshots).
struct LogBox: View {
    static let visibleLines = 8
    let lines: [String]
    /// Opens the log window; shown as a small button in the top-right corner.
    var onExpand: (() -> Void)? = nil

    var body: some View {
        let shown = Array(lines.suffix(Self.visibleLines))
        VStack(alignment: .leading, spacing: 1) {
            Spacer(minLength: 0)
            ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if shown.isEmpty {
                Text("Waiting for output…").foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .padding(.trailing, onExpand == nil ? 0 : 18)     // the expand button's column; no text under it
        .frame(height: 8 * 14 + 12, alignment: .bottom)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
        .textSelection(.enabled)
        .overlay(alignment: .topTrailing) {
            if let onExpand {
                Button(action: onExpand) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(Texts.openLogHelp)
                .accessibilityLabel(Texts.openLogHelp)
                .padding(2)
            }
        }
    }
}
