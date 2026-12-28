import SwiftUI
import AppKit
import CleanCore

// The first-run welcome: four short steps (welcome, found on this Mac, permissions, preview),
// each skippable. Shown once on a fresh install and from Settings › General › Welcome.

/// The steps, in order.
public enum WelcomeStep: Int, CaseIterable, Sendable {
    case welcome, found, permissions, preview

    /// `--welcome-step N` is 1-based.
    public init?(number: Int) { self.init(rawValue: number - 1) }
}

/// The open welcome's step. One per opening of the window.
@MainActor @Observable
public final class WelcomeModel {
    public var step: WelcomeStep
    /// The preview this welcome started (so going back and forth does not start another).
    var startedPreview: UUID?
    public init(step: WelcomeStep = .welcome) { self.step = step }

    var isLast: Bool { step == WelcomeStep.allCases.last }
    func next() { if let s = WelcomeStep(rawValue: step.rawValue + 1) { step = s } }
    func back() { if let s = WelcomeStep(rawValue: step.rawValue - 1) { step = s } }
}

public enum WelcomeRules {
    /// User defaults key: the welcome was closed once (done or skipped). Dry runs keep it in their suite.
    public static let doneKey = "welcomeDone"

    /// The welcome opens by itself only on a fresh install: never shown or skipped before, no
    /// clean in the history, and no preview seen (an install from 0.1 or 0.2 that has cleaned or
    /// previewed is set up already).
    /// `existingInstall`: settings or a launched version were stored before this launch (0.9): an
    /// install updated from an earlier version that never cleaned or previewed is not shown the
    /// welcome unasked either (Settings › General › Welcome still opens it).
    public static func showsAtLaunch(welcomeDone: Bool, settings: CleanCore.Settings, hasHistory: Bool,
                                     existingInstall: Bool = false) -> Bool {
        !welcomeDone && !settings.cleaningReviewed && !hasHistory && !existingInstall
    }
}

// MARK: - Window content

public struct WelcomeView: View {
    let state: AppState
    let actions: any AppActions
    let permissions: any PermissionActions
    let preferences: UIPreferences
    @Bindable var model: WelcomeModel
    /// Opens the Cleaning log on the preview.
    var showPreviewLog: () -> Void = {}
    /// Closes the window (Done, Skip).
    var close: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public static let windowSize = CGSize(width: 620, height: 500)

    public init(state: AppState, actions: any AppActions, permissions: any PermissionActions,
                preferences: UIPreferences, model: WelcomeModel,
                showPreviewLog: @escaping () -> Void = {}, close: @escaping () -> Void = {}) {
        self.state = state; self.actions = actions; self.permissions = permissions
        self.preferences = preferences; self.model = model
        self.showPreviewLog = showPreviewLog; self.close = close
    }

    static let topPadding: CGFloat = 44
    static let sidePadding: CGFloat = 40
    static let footerHeight: CGFloat = 58
    /// Room for a step's content (checked by WelcomeTests).
    static var contentSize: CGSize {
        CGSize(width: windowSize.width - 2 * sidePadding, height: windowSize.height - topPadding - footerHeight - 1 - 12)
    }

    public var body: some View {
        VStack(spacing: 0) {
            stepContent(model.step)
                .id(model.step)
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, Self.sidePadding)
                .padding(.top, Self.topPadding)
            Divider()
            footer
                .padding(.horizontal, 20)
                .frame(height: Self.footerHeight)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.step)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
    }

    @ViewBuilder
    func stepContent(_ step: WelcomeStep) -> some View {
        switch step {
        case .welcome: WelcomeIntro(icon: preferences.appIcon(appearanceIsDark: colorScheme == .dark))
        case .found: WelcomeFound(state: state, actions: actions)
        case .permissions: WelcomePermissions(state: state, permissions: permissions)
        case .preview: WelcomePreview(state: state, actions: actions, model: model, device: preferences.device,
                                      showLog: showPreviewLog)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            StepDots(current: model.step)
            Spacer()
            if !model.isLast {
                Button(Texts.welcomeSkip) { close() }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help(Texts.welcomeSkipHelp)
            }
            if model.step != .welcome {
                Button(Texts.welcomeBack) { model.back() }
            }
            Button(primaryTitle) {
                if model.isLast { close() } else { model.next() }
            }
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
    }

    private var primaryTitle: String {
        switch model.step {
        case .welcome: Texts.welcomeStart
        case .found: Texts.welcomeContinue
        case .permissions: (state.permissions?.isComplete ?? false) ? Texts.welcomeContinue : Texts.welcomeLater
        case .preview: Texts.welcomeDone
        }
    }
}

/// Four dots, the current one filled.
private struct StepDots: View {
    let current: WelcomeStep
    var body: some View {
        HStack(spacing: 7) {
            ForEach(WelcomeStep.allCases, id: \.rawValue) { step in
                Circle()
                    .fill(step == current ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current.rawValue + 1) of \(WelcomeStep.allCases.count)")
    }
}

/// Title and one or two lines under it, the same on every step.
private struct StepHeader: View {
    let title: String
    let text: String
    @AccessibilityFocusState private var headingFocused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
                .onAppear { WelcomeHeadingFocus.move($headingFocused) }
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 1 Welcome

/// A new step's content appears (each step is its own view, `.id(step)`): VoiceOver moves to its
/// heading, so Continue and Back read the new step from the top (1.0). Without VoiceOver nothing changes.
enum WelcomeHeadingFocus {
    static func move(_ focus: AccessibilityFocusState<Bool>.Binding) {
        // After the step's fade-in has put the heading on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { focus.wrappedValue = true }
    }
}

private struct WelcomeIntro: View {
    let icon: NSImage?
    @AccessibilityFocusState private var headingFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: icon ?? NSApp?.applicationIconImage ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 104, height: 104)
                .accessibilityHidden(true)
            Text(Texts.welcomeTitle)
                .font(.title.weight(.semibold))
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
                .onAppear { WelcomeHeadingFocus.move($headingFocused) }
            Text(Texts.welcomeIntro)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Texts.welcomePoints, id: \.title) { point in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: point.symbol)
                            .font(.system(size: 17))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(point.title).font(.callout.weight(.medium))
                            Text(point.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.top, 26)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 2 Found on this Mac

private struct WelcomeFound: View {
    let state: AppState
    let actions: any AppActions
    static let gridRowsShown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(title: Texts.welcomeFoundTitle, text: Texts.welcomeFoundText)
            if let detected = state.detected {
                if detected.installed.isEmpty {
                    Label(Texts.welcomeNothingFound, systemImage: "laptopcomputer")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    FlowLayout(spacing: 8) {
                        ForEach(detected.installed) { tool in ToolChip(title: tool.title) }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Found: \(detected.installed.map(\.title).joined(separator: ", "))")
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(Texts.welcomeLooking).foregroundStyle(.secondary)
                }
            }
            // Two columns of the cleaners that can run here; the others are named underneath.
            let runnable = CleanerID.allCases.filter { state.unavailable[$0] == nil }
            let grid = LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                ForEach(runnable) { id in
                    WelcomeCleanerRow(state: state, actions: actions, id: id)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
                }
            }
            // With many cleaners of your own the grid scrolls inside the step instead of overflowing it.
            if runnable.count > Self.gridRowsShown * 2 {
                ScrollView { grid }
                    .frame(height: CGFloat(Self.gridRowsShown) * 44)
            } else {
                grid
            }
            if let missing = Texts.welcomeNotInstalled(state) {
                Text(missing)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ToolChip: View {
    let title: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(title)
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(.quaternary.opacity(0.7)))
    }
}

/// A cleaner that can run here, with its switch (its subtitle is the tooltip).
private struct WelcomeCleanerRow: View {
    let state: AppState
    let actions: any AppActions
    let id: CleanerID

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: CleanerRow<EmptyView>.icon(id))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(id.title).font(.callout.weight(.medium)).lineLimit(1)
                Text(Texts.welcomeCleanerDetail(id, state: state)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(Texts.subtitle(id, settings: state.settings))
            Spacer(minLength: 6)
            Toggle(id.title, isOn: Binding(
                get: { state.settings.enabledCleaners.contains(id) },
                set: { on in
                    var s = state.settings
                    if on { s.enabledCleaners.insert(id) } else { s.enabledCleaners.remove(id) }
                    if on, s.newCleanersNotice.contains(id) { s.newCleanersNotice = [] }
                    actions.updateSettings(SettingsRules.validated(s))
                }))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

/// Lays chips out in rows, wrapping.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.items.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - 3 Permissions

private struct WelcomePermissions: View {
    let state: AppState
    let permissions: any PermissionActions

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(title: Texts.welcomePermissionsTitle, text: Texts.welcomePermissionsText)
            VStack(spacing: 0) {
                ForEach(Array(PermissionID.allCases.enumerated()), id: \.element) { i, id in
                    if i > 0 { Divider().padding(.leading, 40) }
                    PermissionRow(item: state.permissions?[id] ?? PermissionItem(id: id, state: .unknown),
                                  actions: permissions)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
        }
        // Re-check every 2 s while this step is open, as Settings › Permissions does.
        .task {
            permissions.refreshPermissions()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                permissions.refreshPermissions()
            }
        }
    }
}

// MARK: - 4 Preview

private struct WelcomePreview: View {
    let state: AppState
    let actions: any AppActions
    let model: WelcomeModel
    let device: MacKind
    let showLog: () -> Void

    /// The preview this welcome started, once it exists.
    private var run: PreviewRun? {
        guard let p = state.preview, p.id == model.startedPreview else { return nil }
        return p
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(title: Texts.welcomePreviewTitle, text: Texts.welcomePreviewText)
            HStack(alignment: .center, spacing: 18) {
                MacFace(device: device, face: run.map { $0.isRunning ? MacFace.calm : MiniMood.happy.params } ?? MacFace.calm)
                    .frame(width: 88, height: 72)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Texts.welcomeCouldFree)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(run.map(Texts.welcomeTotal) ?? "…")
                        .font(.system(size: 30, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if let run {
                        Text(run.isRunning ? Texts.previewTotal(run) : Texts.welcomePreviewDone(state.settings))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if let run {
                // Two columns, so nine cleaners fit as well as five.
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 6) {
                    ForEach(run.cleaners) { c in
                        HStack(spacing: 8) {
                            Image(systemName: CleanerRow<EmptyView>.icon(c))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            Text(c.title).font(.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            if let r = run.results[c] {
                                Text(Texts.previewAmount(r))
                                    .font(.callout)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .foregroundStyle(r.outcome == .success && !r.leftToMole ? Color.primary : Color.secondary)
                            } else if run.logs[c] != nil {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Waiting").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
                    }
                }
                HStack(spacing: 6) {
                    Text(Texts.welcomeNothingDeleted).font(.caption).foregroundStyle(.secondary)
                    Button(Texts.welcomeShowDetails, action: showLog)
                        .buttonStyle(.link)
                        .font(.caption)
                }
            } else if state.previewInProgress || isCleaning {
                Text(Texts.welcomePreviewBusy).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: startIfNeeded)
    }

    private var isCleaning: Bool {
        switch state.phase {
        case .cleaning, .asking: true
        default: false
        }
    }

    /// Starts the preview of every enabled cleaner once per opening of the welcome.
    private func startIfNeeded() {
        guard model.startedPreview == nil, !state.previewInProgress, !isCleaning else { return }
        actions.preview(nil)
        model.startedPreview = state.preview?.id
    }
}

/// The menu bar Mac, large, with a face: calm while the preview lists, smiling when it is done.
/// Drawn from the same vector art as the menu bar icon. No animation.
struct MacFace: View {
    let device: MacKind
    let face: MiniFace
    @Environment(\.colorScheme) private var colorScheme

    /// Eyes and a straight mouth: waiting, not worried.
    static let calm = MiniFace(face: 1)

    var body: some View {
        Canvas { context, size in
            let art = MiniIconDrawing.size
            let scale = min(size.width / art.width, size.height / art.height)
            let items = MiniIconDrawing.items(for: MiniIconFrame(face: face), device: device)
            let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
            let palette = MiniIconRenderer.Palette.resolved(for: appearance)
            context.withCGContext { cg in
                cg.translateBy(x: (size.width - art.width * scale) / 2, y: (size.height - art.height * scale) / 2)
                cg.scaleBy(x: scale, y: scale)
                MiniIconRenderer.paint(items, in: cg, palette: palette)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Copy

extension Texts {
    public static let showWelcomeButton = "Show Welcome…"
    public static let welcomeWindowTitle = "Welcome to CleanMyMini"
    public static let welcomeTitle = "Welcome to CleanMyMini"
    public static let welcomeIntro =
        "It watches free space and, when it runs low, clears caches and leftovers you can safely lose."
    public struct WelcomePoint: Sendable { public let symbol: String; public let title: String; public let detail: String }
    public static let welcomePoints: [WelcomePoint] = [
        WelcomePoint(symbol: "magnifyingglass", title: "Looks at what is on this Mac",
                     detail: "Xcode, Homebrew, pnpm, OrbStack, Mole and more. Nothing is opened or changed."),
        WelcomePoint(symbol: "hand.raised", title: "Asks for access when it says why",
                     detail: "Every permission can wait until later."),
        WelcomePoint(symbol: "eye", title: "Shows what a clean would free",
                     detail: "A preview lists it first. Nothing is deleted until you clean."),
    ]
    public static let welcomeStart = "Get Started"
    public static let welcomeContinue = "Continue"
    public static let welcomeLater = "Later"
    public static let welcomeBack = "Back"
    public static let welcomeDone = "Done"
    public static let welcomeSkip = "Skip"
    public static let welcomeSkipHelp = "Close the welcome. It is in Settings › General."

    public static let welcomeFoundTitle = "Found on this Mac"
    public static let welcomeFoundText =
        "Cleaners are on for what you use. Change them here or later in Settings › Cleaners."
    public static let welcomeLooking = "Looking…"
    public static let welcomeNothingFound =
        "No developer tools found. CleanMyMini cleans the power log and Apple AI data."

    public static let welcomePermissionsTitle = "Permissions"
    public static let welcomePermissionsText =
        "The root helper cleans the power log and AI model bundles; Full Disk Access lets it reach them. Choose Later to skip any of these: they stay in Settings › Permissions."

    public static let welcomePreviewTitle = "What could you free?"
    public static let welcomePreviewText = "A preview of every cleaner that is on. It only looks."
    public static let welcomeCouldFree = "Could free today"
    public static let welcomeNothingDeleted = "Nothing was deleted."
    public static let welcomeShowDetails = "Show details"
    public static let welcomePreviewBusy = "A clean or preview is running. Its figures are in the Cleaning log."

    /// The big figure: "14.8 GB", "747 MB+", or "Looking…" while the preview runs.
    public static func welcomeTotal(_ p: PreviewRun) -> String {
        if p.isRunning && p.results.isEmpty { return "Looking…" }
        if p.cleaners.isEmpty { return Format.bytes(0) }
        return Format.bytes(p.totalBytes) + (p.totalIsLowerBound ? "+" : "")
    }

    /// Under the figure once the preview is done.
    public static func welcomePreviewDone(_ s: CleanCore.Settings) -> String {
        s.autoCleanEnabled
            ? "Automatic cleaning is on: it starts when free space is under \(Format.gbSetting(s.thresholdGB))."
            : "Automatic cleaning is off. Clean from the menu bar when you like."
    }
}
