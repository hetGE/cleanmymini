import SwiftUI
import AppKit
import CleanCore

/// The "Cleaning log" window: the stages of one run on the left, the selected stage's log on the right.
public struct LogWindowView: View {
    let state: AppState
    let model: LogWindowModel
    /// Draws the log with SwiftUI Text instead of the AppKit text view (ImageRenderer snapshots).
    var snapshot: Bool = false

    @State private var follow = LogFollow()
    @State private var jumpToken = 0

    public init(state: AppState, model: LogWindowModel) {
        self.state = state
        self.model = model
    }

    init(state: AppState, model: LogWindowModel, snapshot: Bool) {
        self.state = state
        self.model = model
        self.snapshot = snapshot
    }

    private var runInProgress: Bool {
        if case .cleaning = state.phase { return true }
        return false
    }

    private var runningCleaner: CleanerID? {
        runInProgress ? LogRuns.runningCleaner(logs: state.logs, runCleaners: state.runCleaners) : nil
    }

    public var body: some View {
        let content = model.content(logs: state.logs, runCleaners: state.runCleaners, runInProgress: runInProgress)
        HStack(spacing: 0) {
            stageList(content)
                .frame(width: 210)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
            Divider()
            detail(content)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, idealWidth: 760, maxWidth: .infinity, minHeight: 360, idealHeight: 520, maxHeight: .infinity)
        .onChange(of: runningCleaner, initial: true) { _, running in model.observeRunning(running) }
        .onChange(of: runInProgress) { _, running in
            model.runInProgressChanged(running, logs: state.logs, runCleaners: state.runCleaners)
        }
        .onChange(of: SelectionKey(content)) { _, _ in follow.reset() }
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
            if let first = content.stages.compactMap(\.log).first {
                Text(Texts.logRunCaption(first))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            }
            ForEach(content.stages) { stage in
                StageRow(stage: stage, selected: stage.cleaner == content.selected) {
                    model.pick(stage.cleaner, in: content, runInProgress: runInProgress)
                }
            }
            Spacer(minLength: 0)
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
            placeholder(Texts.logEmpty)
        }
    }

    private func header(_ stage: LogStage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: CleanerRow<EmptyView>.icon(stage.cleaner))
                    .foregroundStyle(.secondary)
                Text(stage.cleaner.title)
                    .font(.title3.weight(.semibold))
                Text(Texts.logStatusSentence(stage.status))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(CleanerRow<EmptyView>.color(Texts.stageLabel(stage.status).style))
                Spacer(minLength: 8)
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
                        meta(Texts.logMeta(log, now: ctx.date))
                    }
                } else {
                    meta(Texts.logMeta(log, toolReportedBytes: LogRuns.toolReportedBytes(log, history: state.history)))
                }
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

/// One stage in the left column: icon, title, status; the whole row selects it.
struct StageRow: View {
    let stage: LogStage
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let label = Texts.stageLabel(stage.status)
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
