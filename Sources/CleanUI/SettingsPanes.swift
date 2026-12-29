import SwiftUI
import AppKit
import CleanCore

// MARK: - Row building blocks

/// Rows that are shown only in some states. Everything else is always visible.
public enum SettingsVisibility {
    @MainActor
    public static func isVisible(_ id: SettingID, state: AppState) -> Bool {
        switch id {
        case .targetGB: state.settings.stopAtTargetGB != nil
        case .turnOffRootHelper: state.rootDaemon != .notRegistered
        case .firstPreview: !state.settings.cleaningReviewed
        case .trashMinAge: state.settings.enabledCleaners.contains(.trash)
        case .newCleaners: !Texts.newCleanersToMention(state).isEmpty
        case .scheduleWhen: state.settings.schedule.isOn
        case .updateOffer: state.update.offer != nil
        case .cleanerOther: false
        default: true
        }
    }
}

/// The ids of the rows a pane drew (collected in tests to check them against the catalog).
struct SettingRowsKey: PreferenceKey {
    static let defaultValue: [SettingID] = []
    static func reduce(value: inout [SettingID], nextValue: () -> [SettingID]) { value += nextValue() }
}

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: SettingID? = nil
}

extension EnvironmentValues {
    /// The row the Settings window highlights right now (after a search result was chosen).
    var settingsHighlight: SettingID? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

/// Wraps one row of a pane: reports its id and draws the search highlight behind it.
struct SettingRow<Content: View>: View {
    let id: SettingID
    @ViewBuilder var content: Content
    @Environment(\.settingsHighlight) private var highlighted

    init(_ id: SettingID, @ViewBuilder content: () -> Content) {
        self.id = id
        self.content = content()
    }

    var body: some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(highlighted == id ? 0.22 : 0))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -5)
                    .allowsHitTesting(false)
            }
            .preference(key: SettingRowsKey.self, value: [id])
            .accessibilityIdentifier(id.rawValue)
    }
}

/// Title (from the catalog) and its short helper line.
struct SettingLabel: View {
    let id: SettingID
    var showsDetail = true
    var extraDetail: String? = nil

    init(_ id: SettingID, showsDetail: Bool = true, extraDetail: String? = nil) {
        self.id = id
        self.showsDetail = showsDetail
        self.extraDetail = extraDetail
    }

    var body: some View {
        let entry = SettingsCatalog[id]
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.title)
            let detail = Self.join(showsDetail ? entry.detail : "", extraDetail ?? "")
            if !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension SettingLabel {
    /// "Helper line. Extra." after a sentence, "helper line · extra" after a phrase.
    static func join(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + (a.hasSuffix(".") ? " " : " · ") + b
    }
}

/// Caption under a section, aligned with the rows' text.
struct FormFooter: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A toggle row bound to one Settings field.
struct SettingToggle: View {
    let id: SettingID
    let isOn: Binding<Bool>
    var extraDetail: String? = nil

    var body: some View {
        SettingRow(id) {
            Toggle(isOn: isOn) { SettingLabel(id, extraDetail: extraDetail) }
                .toggleStyle(.switch)
                .accessibilityLabel(SettingsCatalog[id].title)
        }
    }
}

/// A number with a stepper at the trailing edge, the value right next to it.
struct SettingStepper: View {
    let id: SettingID
    let value: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double = 1
    let format: (Double) -> String

    var body: some View {
        SettingRow(id) {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(format(value.wrappedValue))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper(SettingsCatalog[id].title, value: value, in: range, step: step)
                        .labelsHidden()
                        .accessibilityValue(format(value.wrappedValue))
                }
            } label: {
                SettingLabel(id)
            }
        }
    }
}

/// Binding into one settings field that validates and sends every change.
@MainActor
func settingBinding<T>(_ state: AppState, _ actions: any AppActions,
                       _ keyPath: WritableKeyPath<CleanCore.Settings, T>) -> Binding<T> {
    Binding(
        get: { state.settings[keyPath: keyPath] },
        set: { value in
            var s = state.settings
            s[keyPath: keyPath] = value
            actions.updateSettings(SettingsRules.validated(s))
        })
}

extension View {
    /// The grouped form every pane uses; it scrolls only if its content cannot fit (very large text).
    func settingsFormStyle() -> some View {
        self.formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
    }
}

/// Facts about third-party tools the app found, for the Settings window. Filled in by the app.
@MainActor @Observable
public final class ToolInfo {
    /// "Mole 1.78.0 · /opt/homebrew/bin/mo"; nil when unknown or not installed.
    public var moleDescription: String?
    /// What each built-in step runs (the read-only Show script viewer); nil hides the buttons.
    public var script: (@MainActor (CleanerID, CleanCore.Settings) -> CleanerScript)?
    /// Settings › General › Command line tool; nil hides the row (tests, previews).
    public var commandLineTool: CommandLineTool?
    public init(moleDescription: String? = nil,
                script: (@MainActor (CleanerID, CleanCore.Settings) -> CleanerScript)? = nil) {
        self.moleDescription = moleDescription
        self.script = script
    }
}

// MARK: - General

struct GeneralPane: View {
    let state: AppState
    let actions: any AppActions
    let navigation: SettingsNavigation
    @Bindable var preferences: UIPreferences
    var toolInfo: ToolInfo? = nil
    @Environment(\.openAppWindow) private var openAppWindow
    @State private var installingTool = false

    var body: some View {
        Form {
            Section("Startup") {
                SettingToggle(id: .launchAtLogin, isOn: settingBinding(state, actions, \.launchAtLogin))
                SettingRow(.showWelcome) {
                    LabeledContent {
                        Button(Texts.showWelcomeButton) { openAppWindow(.welcome) }
                    } label: {
                        // Title only: General has no room for a helper line (no pane may scroll).
                        SettingLabel(.showWelcome, showsDetail: false)
                    }
                }
            }
            Section("Appearance") {
                SettingRow(.iconDevice) {
                    Picker(selection: $preferences.iconChoice) {
                        Text(preferences.title(for: nil)).tag(MacKind?.none)
                        Divider()
                        ForEach(MacKind.allCases) { kind in
                            Text(kind.name).tag(MacKind?.some(kind))
                        }
                    } label: {
                        SettingLabel(.iconDevice)
                    }
                    .accessibilityLabel(SettingsCatalog[.iconDevice].title)
                }
                SettingRow(.iconStyle) {
                    Picker(selection: $preferences.iconStyle) {
                        ForEach(AppIconStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    } label: {
                        SettingLabel(.iconStyle)
                    }
                    .accessibilityLabel(SettingsCatalog[.iconStyle].title)
                }
                SettingRow(.showIn) {
                    Picker(selection: $preferences.visibility) {
                        ForEach(AppVisibility.allCases) { visibility in
                            Text(visibility.title).tag(visibility)
                        }
                    } label: {
                        SettingLabel(.showIn)
                    }
                    .accessibilityLabel(SettingsCatalog[.showIn].title)
                }
            }
            Section("Status") {
                SettingRow(.permissionStatus) {
                    LabeledContent {
                        HStack(spacing: 10) {
                            Text(Texts.permissionSummary(state.permissions))
                                .foregroundStyle((state.permissions?.isComplete ?? true) ? Color.secondary : Color.orange)
                            Button("Review…") { navigation.open(.permissions) }
                        }
                    } label: {
                        SettingLabel(.permissionStatus)
                    }
                }
                if let tool = toolInfo?.commandLineTool {
                    SettingRow(.commandLineTool) {
                        LabeledContent {
                            HStack(spacing: 10) {
                                Text(CommandLineToolTexts.status(tool))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if case .installed = tool.status {
                                    Button("Remove") { tool.remove() }
                                } else {
                                    Button("Install…") { installingTool = true }
                                }
                            }
                        } label: {
                            // Title only: General has no room for a helper line (no pane may scroll).
                            SettingLabel(.commandLineTool, showsDetail: false)
                        }
                    }
                }
            }
        }
        .settingsFormStyle()
        .sheet(isPresented: $installingTool) {
            if let tool = toolInfo?.commandLineTool {
                CommandLineToolSheet(tool: tool) { installingTool = false }
            }
        }
        .onAppear { toolInfo?.commandLineTool?.refresh() }
        .onChange(of: navigation.commandLineToolRequest, initial: true) { _, wanted in
            guard wanted else { return }
            navigation.commandLineToolRequest = false
            if toolInfo?.commandLineTool != nil { installingTool = true }
        }
    }
}

// MARK: - Disk space

struct DiskPane: View {
    let state: AppState
    let actions: any AppActions

    var body: some View {
        let s = state.settings
        Form {
            Section {
                SettingStepper(id: .warnGB, value: settingBinding(state, actions, \.warnGB),
                               range: min(SettingsRules.warnRange.upperBound, s.thresholdGB + 1)...SettingsRules.warnRange.upperBound,
                               format: Format.gbSetting)
                SettingStepper(id: .thresholdGB, value: settingBinding(state, actions, \.thresholdGB),
                               range: SettingsRules.thresholdRange.lowerBound...max(SettingsRules.thresholdRange.lowerBound, s.warnGB - 1),
                               format: Format.gbSetting)
            } header: {
                Text("Levels")
            } footer: {
                if let disk = state.disk {
                    FormFooter("\(Format.bytes(disk.freeBytes)) free right now.")
                }
            }
            Section("During a clean") {
                SettingToggle(id: .stopAtTarget, isOn: Binding(
                    get: { state.settings.stopAtTargetGB != nil },
                    set: { on in
                        var s = state.settings
                        s.stopAtTargetGB = on ? max(s.warnGB, s.thresholdGB + 1) : nil
                        actions.updateSettings(SettingsRules.validated(s))
                    }))
                if SettingsVisibility.isVisible(.targetGB, state: state) {
                    SettingStepper(id: .targetGB,
                                   value: Binding(
                                    get: { state.settings.stopAtTargetGB ?? state.settings.warnGB },
                                    set: { v in
                                        var s = state.settings
                                        s.stopAtTargetGB = v
                                        actions.updateSettings(SettingsRules.validated(s))
                                    }),
                                   range: min(SettingsRules.targetRange.upperBound, s.thresholdGB + 1)...SettingsRules.targetRange.upperBound,
                                   format: Format.gbSetting)
                }
            }
        }
        .settingsFormStyle()
    }
}

// MARK: - Automatic cleaning

struct AutomaticPane: View {
    let state: AppState
    let actions: any AppActions

    var body: some View {
        Form {
            Section {
                SettingToggle(id: .autoCleanEnabled, isOn: settingBinding(state, actions, \.autoCleanEnabled),
                              extraDetail: "Clean level: \(Format.gbSetting(state.settings.thresholdGB)).")
                if SettingsVisibility.isVisible(.firstPreview, state: state) {
                    SettingRow(.firstPreview) {
                        LabeledContent {
                            HStack(spacing: 8) {
                                Button(Texts.previewButton) { actions.preview(nil) }
                                    .disabled(state.previewInProgress)
                                    .help(Texts.previewHelp)
                                Button("Allow now") { actions.allowAutomaticCleaning() }
                                    .help("Let automatic cleaning start without a preview")
                            }
                        } label: {
                            SettingLabel(.firstPreview)
                        }
                    }
                }
            }
            Section {
                SettingRow(.schedule) {
                    Picker(selection: scheduleBinding(\.kind)) {
                        ForEach(CleaningSchedule.Kind.allCases, id: \.self) { k in
                            Text(Texts.scheduleKindName(k)).tag(k)
                        }
                    } label: {
                        SettingLabel(.schedule)
                    }
                    .accessibilityLabel(SettingsCatalog[.schedule].title)
                }
                if SettingsVisibility.isVisible(.scheduleWhen, state: state) {
                    SettingRow(.scheduleWhen) {
                        LabeledContent {
                            HStack(spacing: 6) {
                                dayPicker
                                timePicker
                            }
                        } label: {
                            SettingLabel(.scheduleWhen, extraDetail: Texts.scheduleNextLine(state.scheduleNext, now: state.now()))
                        }
                    }
                }
            } header: {
                Text("Schedule")
            } footer: {
                if state.settings.schedule.isOn { FormFooter(Texts.scheduleRules) }
            }
            Section("Timing") {
                SettingStepper(id: .cooldownHours, value: settingBinding(state, actions, \.cooldownHours),
                               range: SettingsRules.cooldownRange, format: { "\(Int($0)) h" })
                SettingStepper(id: .snoozeMinutes, value: settingBinding(state, actions, \.snoozeMinutes),
                               range: SettingsRules.snoozeRange, step: 5, format: { "\(Int($0)) min" })
            }
        }
        .settingsFormStyle()
    }

    private func scheduleBinding<T>(_ keyPath: WritableKeyPath<CleaningSchedule, T>) -> Binding<T> {
        Binding(
            get: { state.settings.schedule[keyPath: keyPath] },
            set: { value in
                var s = state.settings
                s.schedule[keyPath: keyPath] = value
                actions.updateSettings(SettingsRules.validated(s))
            })
    }

    @ViewBuilder private var dayPicker: some View {
        if state.settings.schedule.kind == .monthly {
            Picker("Day of the month", selection: scheduleBinding(\.dayOfMonth)) {
                ForEach(Array(CleaningSchedule.dayOfMonthRange), id: \.self) { d in
                    Text("the \(Format.ordinal(d))").tag(d)
                }
            }
            .labelsHidden()
            .fixedSize()
        } else {
            Picker("Day", selection: scheduleBinding(\.weekday)) {
                ForEach(Texts.weekdayOrder, id: \.self) { d in
                    Text(Texts.weekdayNames[d - 1]).tag(d)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var timePicker: some View {
        Picker("Time", selection: Binding(
            get: { state.settings.schedule.hour * 60 + state.settings.schedule.minute },
            set: { v in
                var s = state.settings
                s.schedule.hour = v / 60
                s.schedule.minute = v % 60
                actions.updateSettings(SettingsRules.validated(s))
            })) {
            // A time set elsewhere (not on the half hour) stays selectable.
            let current = state.settings.schedule.hour * 60 + state.settings.schedule.minute
            let times = Set(Texts.scheduleTimes.map { $0.0 * 60 + $0.1 }).union([current]).sorted()
            ForEach(times, id: \.self) { t in
                Text(Format.clockTime(hour: t / 60, minute: t % 60)).tag(t)
            }
        }
        .labelsHidden()
        .fixedSize()
        .monospacedDigit()
    }
}

// MARK: - Cleaners

/// One cleaner: its switch (or "Not installed"), its Script… button and its notes.
struct CleanerSettingRow: View {
    let id: CleanerID
    let state: AppState
    let actions: any AppActions
    var toolInfo: ToolInfo?
    @Binding var scriptFor: CleanerID?

    var body: some View {
        let unavailable = state.unavailable[id]
        let notes = Texts.cleanerSettingNotes(id, state: state)
        let isOn = Binding(
            get: { state.settings.enabledCleaners.contains(id) },
            set: { on in
                var s = state.settings
                if on { s.enabledCleaners.insert(id) } else { s.enabledCleaners.remove(id) }
                // Switching on a cleaner the update announced answers the note.
                if on, s.newCleanersNotice.contains(id) { s.newCleanersNotice = [] }
                actions.updateSettings(SettingsRules.validated(s))
            })
        SettingRow(.cleaner(id)) {
            LabeledContent {
                HStack(spacing: 10) {
                    if toolInfo?.script != nil {
                        Button(Texts.showScriptButton) { scriptFor = id }
                            .controlSize(.small)
                            .help(Texts.showScriptHelp(id))
                            .accessibilityLabel(Texts.showScriptHelp(id))
                    }
                    if let unavailable {
                        // No dead switch: the tool is not on this Mac (Settings follow detection).
                        Text(Texts.unavailableLabel(unavailable))
                            .foregroundStyle(.secondary)
                            .help(unavailable)
                    } else {
                        Toggle(SettingsCatalog[.cleaner(id)].title, isOn: isOn)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                }
            } label: {
                SettingLabel(.cleaner(id), extraDetail: notes.isEmpty ? nil : notes)
            }
        }
    }
}

/// The note an update leaves for an existing install: new cleaners are there, and off.
struct NewCleanersNote: View {
    let state: AppState
    let actions: any AppActions
    let navigation: SettingsNavigation?
    /// The search row lives in Cleaners; Developer Tools shows the same note without it.
    var isSearchRow = true

    var body: some View {
        let ids = Texts.newCleanersToMention(state)
        if !ids.isEmpty {
            if isSearchRow {
                SettingRow(.newCleaners) { note(ids) }
            } else {
                note(ids)
            }
        }
    }

    private func note(_ ids: [CleanerID]) -> some View {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "sparkle").foregroundStyle(Color.accentColor)
                    Text(Texts.newCleanersNote(ids))
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let navigation, ids.contains(where: { SettingsCatalog.pane(of: $0) != navigation.pane }) {
                        Button("Developer Tools…") { navigation.open(.developer) }
                            .controlSize(.small)
                    }
                    Button("Got it") {
                        var s = state.settings
                        s.newCleanersNotice = []
                        actions.updateSettings(s)
                    }
                    .controlSize(.small)
                }
    }
}

/// Cleaners pane: macOS data, the Trash and Mole (developer tools have their own pane).
struct CleanersPane: View {
    let state: AppState
    let actions: any AppActions
    var toolInfo: ToolInfo? = nil
    var navigation: SettingsNavigation? = nil
    @State private var scriptFor: CleanerID?

    var body: some View {
        Form {
            if !Texts.newCleanersToMention(state).isEmpty {
                Section { NewCleanersNote(state: state, actions: actions, navigation: navigation) }
            }
            Section(CleanerGroup.system.title) {
                ForEach(CleanerRegistry.ids(in: .system)) { id in
                    CleanerSettingRow(id: id, state: state, actions: actions, toolInfo: toolInfo, scriptFor: $scriptFor)
                }
            }
            Section {
                ForEach(CleanerRegistry.ids(in: .other)) { id in
                    CleanerSettingRow(id: id, state: state, actions: actions, toolInfo: toolInfo, scriptFor: $scriptFor)
                    if id == .trash, SettingsVisibility.isVisible(.trashMinAge, state: state) {
                        SettingStepper(id: .trashMinAge,
                                       value: Binding(get: { Double(state.settings.trashMinAgeDays) },
                                                      set: { v in
                                                          var s = state.settings
                                                          s.trashMinAgeDays = Int(v)
                                                          actions.updateSettings(SettingsRules.validated(s))
                                                      }),
                                       range: SettingsRules.trashAgeRange, step: 1,
                                       format: { "\(Int($0)) days" })
                    }
                }
            } header: {
                Text(CleanerGroup.other.title)
            } footer: {
                FormFooter("Cleaners run in this order, then your own; Mole runs last. Script… shows what each one runs.")
            }
        }
        .settingsFormStyle()
        .modifier(ScriptSheet(state: state, toolInfo: toolInfo, navigation: navigation, scriptFor: $scriptFor, pane: .cleaners))
    }
}

/// Developer Tools pane: the cleaners of developer tools, each with the tool's own commands.
struct DeveloperToolsPane: View {
    let state: AppState
    let actions: any AppActions
    var toolInfo: ToolInfo? = nil
    var navigation: SettingsNavigation? = nil
    @State private var scriptFor: CleanerID?

    var body: some View {
        Form {
            if !Texts.newCleanersToMention(state).isEmpty {
                Section { NewCleanersNote(state: state, actions: actions, navigation: navigation, isSearchRow: false) }
            }
            Section {
                ForEach(CleanerRegistry.ids(in: .developer)) { id in
                    CleanerSettingRow(id: id, state: state, actions: actions, toolInfo: toolInfo, scriptFor: $scriptFor)
                }
            } header: {
                Text("Included in every clean")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    FormFooter(Texts.developerToolsFooter(state))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .settingsFormStyle()
        .modifier(ScriptSheet(state: state, toolInfo: toolInfo, navigation: navigation, scriptFor: $scriptFor, pane: .developer))
    }
}

/// The read-only script viewer of a pane's cleaners, also opened by `--show-script`.
struct ScriptSheet: ViewModifier {
    let state: AppState
    let toolInfo: ToolInfo?
    let navigation: SettingsNavigation?
    @Binding var scriptFor: CleanerID?
    let pane: SettingsPane

    func body(content: Content) -> some View {
        content
            .sheet(item: $scriptFor) { id in
                if let script = toolInfo?.script?(id, state.settings) {
                    ScriptViewer(script: script) { scriptFor = nil }
                }
            }
            .onChange(of: navigation?.scriptRequest, initial: true) { _, request in
                guard let request, SettingsCatalog.pane(of: request) == pane else { return }
                scriptFor = request
                navigation?.scriptRequest = nil
            }
    }
}

/// Footer under a cleaner's own pane when that cleaner is switched off.
private struct CleanerOffFooter: View {
    let state: AppState
    let cleaner: CleanerID
    let navigation: SettingsNavigation
    /// Say so when the cleaner's tool is not on this Mac (the Mole pane says it in its Tool row).
    var showsUnavailable = true

    var body: some View {
        if let reason = state.unavailable[cleaner] {
            if showsUnavailable {
                Text("\(reason). Its settings apply once it is installed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if !state.settings.enabledCleaners.contains(cleaner) {
            HStack(spacing: 4) {
                Text("\(cleaner.title) is turned off.")
                Button("Cleaners…") { navigation.open(.cleaners) }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Apple AI

struct AppleAIPane: View {
    let state: AppState
    let actions: any AppActions
    let navigation: SettingsNavigation

    var body: some View {
        Form {
            Section {
                SettingToggle(id: .appleAIModelBundles, isOn: settingBinding(state, actions, \.appleAIIncludeModelBundles))
            } header: {
                Text("Model bundles")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    FormFooter(state.appleAIBundlesProtected ? Texts.appleAIBundlesProtectedNote
                               : "Bundles are removed by the root helper. User caches in ~/Library are always cleared.")
                    CleanerOffFooter(state: state, cleaner: .appleAI, navigation: navigation)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .settingsFormStyle()
    }
}

// MARK: - OrbStack

struct OrbStackPane: View {
    let state: AppState
    let actions: any AppActions
    let navigation: SettingsNavigation

    var body: some View {
        Form {
            Section {
                SettingRow(.orbMode) {
                    Picker(selection: settingBinding(state, actions, \.orbMode)) {
                        ForEach(Texts.orbModesInMenu, id: \.self) { mode in
                            Text(Texts.orbModeTitle(mode)).tag(mode)
                        }
                    } label: {
                        SettingLabel(.orbMode, extraDetail: Texts.orbModeExplanation(state.settings.orbMode))
                    }
                    .accessibilityLabel(SettingsCatalog[.orbMode].title)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if state.settings.orbMode.deletesVolumes {
                        Label("Volumes hold local dev databases. Preview shows what OrbStack holds before anything goes.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        FormFooter("New installs use this mode. A full reset frees more but deletes volumes and Linux machines.")
                    }
                    CleanerOffFooter(state: state, cleaner: .orbstack, navigation: navigation)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .settingsFormStyle()
    }
}

// MARK: - Mole

struct MolePane: View {
    let state: AppState
    let actions: any AppActions
    let toolInfo: ToolInfo
    let navigation: SettingsNavigation
    @State private var editingKeepList = false

    var body: some View {
        let unavailable = state.unavailable[.mole]
        Form {
            Section {
                SettingToggle(id: .moleLeaveTrash, isOn: settingBinding(state, actions, \.moleLeaveTrash))
                    .disabled(unavailable != nil)
                if !state.settings.moleLeaveTrash {
                    Label(Texts.moleTrashOffWarning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Trash")
            }
            Section {
                SettingRow(.moleKeepPaths) {
                    LabeledContent {
                        HStack(spacing: 10) {
                            Text(Texts.moleKeepSummary(state.settings.moleKeepPaths))
                                .foregroundStyle(.secondary)
                            Button("Edit…") { editingKeepList = true }
                        }
                    } label: {
                        SettingLabel(.moleKeepPaths)
                    }
                }
                .disabled(unavailable != nil)
            } header: {
                Text("Keep")
            }
            Section {
                SettingRow(.moleInstalled) {
                    LabeledContent {
                        Text(Texts.moleCaption(description: toolInfo.moleDescription, unavailable: unavailable))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        SettingLabel(.moleInstalled)
                    }
                }
            } header: {
                Text("Tool")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    FormFooter("Mole is a separate open-source tool (GPL-3.0). CleanMyMini runs your installed copy and does not include it.")
                    CleanerOffFooter(state: state, cleaner: .mole, navigation: navigation, showsUnavailable: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .settingsFormStyle()
        .sheet(isPresented: $editingKeepList) {
            MoleKeepPathsSheet(state: state, actions: actions) { editingKeepList = false }
        }
    }
}

// MARK: - History

struct HistoryPane: View {
    let history: [RunRecord]
    var totals: CleaningTotals = CleaningTotals()

    var body: some View {
        Group {
            if history.isEmpty && totals.isEmpty {
                ContentUnavailableView("No cleans yet", systemImage: "clock",
                                       description: Text("Finished cleans appear here."))
            } else {
                Form {
                    if let line = Texts.totalsLine(totals) {
                        Section {
                            TotalsHeader(totals: totals, line: line)
                        }
                    }
                    Section {
                        ForEach(history) { record in
                            HistoryRow(record: record)
                        }
                    } header: {
                        Text("Latest cleans")
                    }
                }
                .settingsFormStyle()
            }
        }
        .preference(key: SettingRowsKey.self, value: [.history])
        .environment(\.settingsHighlight, nil)
    }
}

/// "Freed 212 GB since March 2026", how many cleans, and what each cleaner freed (from the running
/// totals, which outlive the trimming of the list below).
private struct TotalsHeader: View {
    let totals: CleaningTotals
    let line: String
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(line).font(.title3.weight(.semibold)).foregroundStyle(Color.freedText)
            Text(Texts.totalsDetail(totals)).font(.callout).foregroundStyle(.secondary)
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 6) {
                    // Two columns, so nine cleaners take five lines.
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 3) {
                        let items = totals.cleanersByFreed
                        ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { i in
                            GridRow {
                                cell(items[i])
                                if i + 1 < items.count { cell(items[i + 1]) } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                            }
                        }
                    }
                    Text(Texts.totalsHonesty)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            } label: {
                Text("Per cleaner").font(.callout)
            }
            .padding(.top, 2)
        }
        .monospacedDigit()
        .padding(.vertical, 2)
    }

    private func cell(_ item: (CleanerID, CleaningTotals.PerCleaner)) -> some View {
        let t = Texts.perCleanerTotal(item.0, item.1)
        return HStack {
            Text(t.name).lineLimit(1)
            Spacer(minLength: 6)
            Text(t.figure).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct HistoryRow: View {
    let record: RunRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.dayTime(record.date)).fontWeight(.semibold)
                Text(Texts.triggerName(record.trigger))
                    .font(.caption)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
                Spacer()
                Text("freed \(Format.bytes(Texts.freedBytes(record)))")
                    .foregroundStyle(Color.freedText)
            }
            Text("\(Format.bytes(record.freeBytesBefore)) → \(Format.bytes(record.freeBytesAfter)) free")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(record.results, id: \.cleaner) { r in
                Text(Texts.outcomeLine(r)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - About

struct AboutPane: View {
    /// Info.plist of the running app; nil shows "Version unknown".
    var info: [String: Any]?
    var icon: NSImage?
    /// "Freed 212 GB since March 2026" under the description; nil before the first clean.
    var totalsLine: String? = nil

    var body: some View {
        // Centred in the pane when it fits; taller than the pane (larger text), it scrolls instead of
        // spilling past the window (0.9: `containerRelativeFrame` fixed the height to the pane's, so
        // anything taller was drawn outside it and could not be scrolled to).
        GeometryReader { geo in
            ScrollView {
                content
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// The pane's content at its own height (the layout tests measure it).
    var content: some View {
        VStack(spacing: 0) {
            Image(nsImage: icon ?? NSApp?.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text(Texts.appName)
                .font(.title.weight(.semibold))
                .padding(.top, 8)
            SettingRow(.version) {
                Text(Texts.versionLine(info))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.top, 4)
            Text(Texts.byline)
                .font(.callout.weight(.medium))
                .padding(.top, 2)
            Text(Texts.aboutDescription)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
                .padding(.top, 14)
            if let totalsLine {
                Text(totalsLine)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.freedText)
                    .monospacedDigit()
                    .padding(.top, 8)
            }
            SettingRow(.acknowledgements) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(SettingsCatalog[.acknowledgements].title).font(.caption.weight(.semibold))
                    Text(Texts.acknowledgementsText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.6)))
            }
            .frame(maxWidth: 420)
            .padding(.top, 18)
            Text(Texts.copyright)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 18)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}
