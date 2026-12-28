import SwiftUI
import AppKit
import CleanCore

/// The "Cleaning log" window: the stages of one run on the left, the selected stage's log on the right.
public struct LogWindowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: AppState
    let model: LogWindowModel
    let actions: (any AppActions)?
    /// Facts about the tools, including what each step runs (the Show script sheet).
    let toolInfo: ToolInfo?
    /// Brings up the popover or main window (a clean started from the preview is asking).
    var showPanel: () -> Void = {}
    /// Draws the log with SwiftUI Text instead of the AppKit text view (ImageRenderer snapshots).
    var snapshot: Bool = false

    @State private var follow = LogFollow()
    @State private var jumpToken = 0
    @State private var scriptFor: CleanerID?
    /// The stage list has keyboard focus: ↑ and ↓ move the selection (1.0).
    @FocusState private var stagesFocused: Bool

    public init(state: AppState, model: LogWindowModel, actions: (any AppActions)? = nil, toolInfo: ToolInfo? = nil,
                showPanel: @escaping () -> Void = {}) {
        self.state = state
        self.model = model
        self.actions = actions
        self.toolInfo = toolInfo
        self.showPanel = showPanel
    }

    init(state: AppState, model: LogWindowModel, snapshot: Bool, actions: (any AppActions)? = nil) {
        self.state = state
        self.model = model
        self.actions = actions
        self.toolInfo = nil
        self.snapshot = snapshot
    }

    private var runInProgress: Bool {
        if case .cleaning = state.phase { return true }
        return false
    }

    /// The Preview is on screen (the window was opened on it and no clean has taken over).
    private var preview: PreviewRun? {
        model.mode == .preview ? state.preview : nil
    }

    /// Logs, stages and progress of what the window shows: the preview's, or the cleaning runs'.
    private var shownLogs: [CleanerID: CleanerLog] { preview?.logs ?? state.logs }
    private var shownCleaners: [CleanerID] { preview?.cleaners ?? state.runCleaners }
    private var shownInProgress: Bool { preview.map(\.isRunning) ?? runInProgress }

    private var runningCleaner: CleanerID? {
        shownInProgress ? LogRuns.runningCleaner(logs: shownLogs, runCleaners: shownCleaners) : nil
    }

    public var body: some View {
        let content = model.content(logs: shownLogs, runCleaners: shownCleaners, runInProgress: shownInProgress)
        VStack(spacing: 0) {
            if let preview {
                PreviewBanner()
                Divider()
                main(content)
                Divider()
                previewFooter(preview)
            } else {
                main(content)
            }
        }
        .frame(minWidth: 560, idealWidth: 760, maxWidth: .infinity, minHeight: 360, idealHeight: 520, maxHeight: .infinity)
        .onChange(of: runningCleaner, initial: true) { _, running in model.observeRunning(running) }
        .onChange(of: runInProgress) { _, running in
            model.runInProgressChanged(running, logs: state.logs, runCleaners: state.runCleaners)
        }
        .onChange(of: state.preview?.isRunning ?? false) { _, running in
            model.previewInProgressChanged(running, preview: state.preview)
        }
        .onChange(of: SelectionKey(content)) { _, _ in follow.reset() }
        .sheet(item: $scriptFor) { id in
            if let script = toolInfo?.script?(id, state.settings) {
                ScriptViewer(script: script) { scriptFor = nil }
            }
        }
    }

    private func main(_ content: LogWindowContent) -> some View {
        HStack(spacing: 0) {
            stageList(content)
                .frame(width: 210)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
            Divider()
            detail(content)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Preview footer

    private func previewFooter(_ p: PreviewRun) -> some View {
        let asking: Bool = { if case .asking = state.phase { return true }; return false }()
        return HStack(spacing: 10) {
            if p.isRunning { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 1) {
                Text(Texts.previewTotal(p))
                    .font(.callout.weight(p.isRunning ? .regular : .semibold))
                    .monospacedDigit()
                if asking {
                    Text(Texts.previewAskingFooter)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if asking {
                Button(Texts.previewAskingButton) { showPanel() }
            }
            Button(Texts.previewCleanButton(p.scope)) {
                switch p.scope {
                case .all: actions?.cleanAllNow()
                case .single(let c): actions?.runSingle(c)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(p.isRunning || p.cleaners.isEmpty || PopoverMode.of(state.phase) != .monitoring || actions == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Changes when another log is shown in the right pane.
    private struct SelectionKey: Equatable {
        var cleaner: CleanerID?
        var runID: UUID?
        init(_ c: LogWindowContent) { cleaner = c.selected; runID = c.selectedStage?.log?.runID }
    }

    // MARK: Stages

    private func stageList(_ content: LogWindowContent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Texts.stagesHeading)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            if let preview {
                Text("Preview · \(Format.dayTime(preview.startedAt))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            } else if let first = content.stages.compactMap(\.log).first {
                Text(Texts.logRunCaption(first))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            }
            // With many cleaners (your own included) the stages scroll, following the selected one.
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(content.stages) { stage in
                            StageRow(stage: stage, selected: stage.cleaner == content.selected,
                                     label: preview.map { Texts.previewStageLabel(stage.status, result: $0.results[stage.cleaner]) },
                                     busy: preview?.busy[stage.cleaner] != nil) {
                                model.pick(stage.cleaner, in: content, runInProgress: shownInProgress)
                                stagesFocused = true
                            }
                            .id(stage.cleaner)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.automatic)
                // After a click on a stage (or Tab), ↑ and ↓ select the stage above or below.
                .focusable()
                .focused($stagesFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    guard let next = content.stage(movedBy: press.key == .upArrow ? -1 : 1) else { return .ignored }
                    if next != content.selected { model.pick(next, in: content, runInProgress: shownInProgress) }
                    return .handled
                }
                .onChange(of: content.selected, initial: true) { _, selected in
                    guard let selected else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo(selected, anchor: nil) }
                }
            }
        }
        .padding(10)
    }

    // MARK: Detail

    @ViewBuilder private func detail(_ content: LogWindowContent) -> some View {
        if let stage = content.selectedStage {
            VStack(alignment: .leading, spacing: 0) {
                header(stage)
                    .padding(14)
                    .layoutPriority(1)
                Divider()
                logBody(stage)
                    .frame(minHeight: 0, maxHeight: .infinity)
            }
        } else {
            placeholder(preview == nil ? Texts.logEmpty : Texts.previewEmpty)
        }
    }

    private func header(_ stage: LogStage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: CleanerRow<EmptyView>.icon(stage.cleaner))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(stage.cleaner.title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let preview {
                    let result = preview.results[stage.cleaner]
                    Text(Texts.previewStatusSentence(stage.status, result: result))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(CleanerRow<EmptyView>.color(Texts.previewStageLabel(stage.status, result: result).style))
                } else {
                    Text(Texts.logStatusSentence(stage.status))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(CleanerRow<EmptyView>.color(Texts.stageLabel(stage.status).style))
                }
                Spacer(minLength: 8)
                if toolInfo?.script != nil {
                    Button {
                        scriptFor = stage.cleaner
                    } label: {
                        Label(Texts.showScriptButton, systemImage: "doc.plaintext")
                    }
                    .controlSize(.small)
                    .help(Texts.showScriptHelp(stage.cleaner))
                }
                Button {
                    if let log = stage.log { Self.copy(Texts.logCopyText(log)) }
                } label: {
                    Label(Texts.copyLog, systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(stage.log == nil)
                .help(Texts.copyLogHelp)
            }
            if let log = stage.log {
                if log.isRunning && !snapshot {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        meta(preview == nil ? Texts.logMeta(log, now: ctx.date) : Texts.previewMeta(log, now: ctx.date))
                    }
                } else if preview != nil {
                    meta(Texts.previewMeta(log))
                } else {
                    meta(Texts.logMeta(log, toolReportedBytes: LogRuns.toolReportedBytes(log, history: state.history)))
                }
            }
            if let busy = preview?.busy[stage.cleaner] {
                Text(LogLinesText.previewBusy(busy))
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            if let reason = Texts.logReason(stage.status) {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(Self.isSkipped(stage.status) ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.top, 2)
            }
        }
    }

    private static func isSkipped(_ s: StageStatus) -> Bool {
        if case .skipped = s { return true }
        return false
    }

    private func meta(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private func logBody(_ stage: LogStage) -> some View {
        if let log = stage.log {
            ZStack(alignment: .bottomTrailing) {
                if snapshot {
                    LogLinesSnapshot(log: log)
                } else {
                    LogTextView(log: log, following: follow.following, jumpToken: jumpToken) { atBottom in
                        follow.scrolled(atBottom: atBottom)
                    }
                }
                if follow.showsJumpButton {
                    Button {
                        follow.jumpToLatest()
                        jumpToken += 1
                    } label: {
                        Label(Texts.jumpToLatest, systemImage: "arrow.down.to.line")
                    }
                    .controlSize(.small)
                    .padding(12)
                }
            }
        } else {
            placeholder(stage.status == .noLog ? Texts.logEmpty : Texts.logWaiting)
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

/// "Preview — nothing is deleted" across the top of the log window in preview mode.
struct PreviewBanner: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "eye")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(Texts.previewBanner)
                    .font(.headline)
                Text(Texts.previewBannerDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.12))
        .accessibilityElement(children: .combine)
    }
}

/// The busy line under a preview's header (same words as the log line).
enum LogLinesText {
    static func previewBusy(_ reason: String) -> String {
        var r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = r.last, !".!?".contains(last) { r += "." }
        return "In use: \(r) A clean would ask before this step."
    }
}

/// One stage in the left column: icon, title, status; the whole row selects it.
struct StageRow: View {
    let stage: LogStage
    let selected: Bool
    /// The text under the title, when not the cleaning run's (the preview's "would free …").
    var label: RowTrailing? = nil
    /// The preview found this cleaner's tool in use (a clean would ask first).
    var busy: Bool = false
    let action: () -> Void

    var body: some View {
        let label = self.label ?? Texts.stageLabel(stage.status)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: CleanerRow<EmptyView>.icon(stage.cleaner))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(stage.cleaner.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(label.text)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(CleanerRow<EmptyView>.color(label.style))
                }
                Spacer(minLength: 4)
                glyph
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)      // a spinner here took the row's button role (0.9)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(Texts.rowHelp(stepStatus) ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var stepStatus: StepStatus {
        switch stage.status {
        case .failed(let r): .failed(r)
        case .skipped(let r): .skipped(r)
        default: .idle
        }
    }

    @ViewBuilder private var glyph: some View {
        if busy && stage.status != .running {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else {
            statusGlyph
        }
    }

    @ViewBuilder private var statusGlyph: some View {
        switch stage.status {
        case .running: ProgressView().controlSize(.small).scaleEffect(0.8)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .waiting: Image(systemName: "clock").foregroundStyle(.tertiary)
        case .noLog: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        }
    }
}
