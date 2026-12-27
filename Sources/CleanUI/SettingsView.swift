import SwiftUI
import AppKit
import CleanCore

/// Settings and history window. Every change goes through `SettingsRules.validated` and
/// `actions.updateSettings`; the view never writes `state.settings` itself.
public struct SettingsView: View {
    let state: AppState
    let actions: any AppActions

    public init(state: AppState, actions: any AppActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        TabView {
            GeneralSettings(state: state, actions: actions)
                .tabItem { Label("General", systemImage: "gearshape") }
            CleanerSettings(state: state, actions: actions)
                .tabItem { Label("Cleaners", systemImage: "sparkles") }
            HistoryList(history: state.history)
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
        }
        .frame(width: 520, height: 460)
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

struct GeneralSettings: View {
    let state: AppState
    let actions: any AppActions
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Automatic cleaning") {
                Toggle("Clean automatically when space runs low", isOn: settingBinding(state, actions, \.autoCleanEnabled))
                GBStepper(title: "Clean when free space is under",
                          value: settingBinding(state, actions, \.thresholdGB),
                          range: SettingsRules.thresholdRange.lowerBound...max(SettingsRules.thresholdRange.lowerBound, state.settings.warnGB - 1))
                GBStepper(title: "Warn (amber menu bar) under",
                          value: settingBinding(state, actions, \.warnGB),
                          range: min(SettingsRules.warnRange.upperBound, state.settings.thresholdGB + 1)...SettingsRules.warnRange.upperBound)
                Stepper(value: settingBinding(state, actions, \.cooldownHours), in: SettingsRules.cooldownRange, step: 1) {
                    LabeledContent("Wait between automatic cleans", value: "\(Int(state.settings.cooldownHours)) h")
                }
                Stepper(value: settingBinding(state, actions, \.snoozeMinutes), in: SettingsRules.snoozeRange, step: 5) {
                    LabeledContent("Ask again after “Not now”", value: "\(Int(state.settings.snoozeMinutes)) min")
                }
                Toggle("Stop once free space is above a target", isOn: Binding(
                    get: { state.settings.stopAtTargetGB != nil },
                    set: { on in
                        var s = state.settings
                        s.stopAtTargetGB = on ? max(s.warnGB, s.thresholdGB + 1) : nil
                        actions.updateSettings(SettingsRules.validated(s))
                    }))
                if state.settings.stopAtTargetGB != nil {
                    GBStepper(title: "Target free space",
                              value: Binding(
                                get: { state.settings.stopAtTargetGB ?? state.settings.warnGB },
                                set: { v in
                                    var s = state.settings
                                    s.stopAtTargetGB = v
                                    actions.updateSettings(SettingsRules.validated(s))
                                }),
                              range: min(SettingsRules.targetRange.upperBound, state.settings.thresholdGB + 1)...SettingsRules.targetRange.upperBound)
                    Text("Remaining cleaners are skipped once free space reaches the target.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("App") {
                Toggle("Launch at login", isOn: settingBinding(state, actions, \.launchAtLogin))
            }
            Section("Permissions") {
                LabeledContent("Status") {
                    HStack(spacing: 8) {
                        Text(Texts.permissionSummary(state.permissions))
                            .foregroundStyle((state.permissions?.isComplete ?? true) ? Color.secondary : Color.orange)
                        Button("Permissions…") {
                            NSApp.activate(ignoringOtherApps: true)
                            openWindow(id: CleanMyMiniScene.permissionsWindowID)
                        }
                    }
                }
                if state.rootDaemon != .notRegistered {
                    HStack {
                        Text("Power log and AI model bundles are skipped while the root helper is off.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Turn off root helper", role: .destructive) { actions.unregisterRootDaemon() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct GBStepper: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        Stepper(value: $value, in: range, step: 1) {
            LabeledContent(title, value: Format.gbSetting(value))
        }
        .monospacedDigit()
    }
}

struct CleanerSettings: View {
    let state: AppState
    let actions: any AppActions

    var body: some View {
        Form {
            Section("Cleaners") {
                ForEach(CleanerID.allCases) { id in
                    Toggle(isOn: Binding(
                        get: { state.settings.enabledCleaners.contains(id) },
                        set: { on in
                            var s = state.settings
                            if on { s.enabledCleaners.insert(id) } else { s.enabledCleaners.remove(id) }
                            actions.updateSettings(SettingsRules.validated(s))
                        })) {
                        VStack(alignment: .leading) {
                            Text(id.title)
                            Text(id.subtitle + (id.needsRoot ? " · needs root helper" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("OrbStack") {
                Picker("Mode", selection: settingBinding(state, actions, \.orbMode)) {
                    ForEach(OrbMode.allCases, id: \.self) { mode in
                        Text(Texts.orbModeTitle(mode)).tag(mode)
                    }
                }
                Text(Texts.orbModeExplanation(state.settings.orbMode))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Apple AI") {
                Toggle("Remove Apple AI model bundles", isOn: settingBinding(state, actions, \.appleAIIncludeModelBundles))
                Text("Bundles can affect coding assistance and Siri voices until macOS downloads them again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct HistoryList: View {
    let history: [RunRecord]

    var body: some View {
        if history.isEmpty {
            ContentUnavailableView("No cleans yet", systemImage: "clock",
                                   description: Text("Finished cleans appear here."))
        } else {
            List(history) { record in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(Format.dayTime(record.date)).font(.headline)
                        Text(Texts.triggerName(record.trigger))
                            .font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(.quaternary))
                        Spacer()
                        Text("freed \(Format.bytes(Texts.freedBytes(record)))")
                            .foregroundStyle(.green)
                    }
                    Text("\(Format.bytes(record.freeBytesBefore)) → \(Format.bytes(record.freeBytesAfter)) free")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(record.results, id: \.cleaner) { r in
                        Text(Texts.outcomeLine(r)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .padding(.vertical, 3)
            }
        }
    }
}
