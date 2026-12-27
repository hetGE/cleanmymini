import SwiftUI
import CleanCore

/// Settings › Permissions: one compact row per PermissionID with its state and the button that
/// fixes it; the step-by-step instructions sit behind the row's info button. This is the only
/// permissions interface: the popover's "Set up…" opens Settings on this pane.
struct PermissionsPane: View {
    let state: AppState
    let actions: any AppActions
    let permissions: any PermissionActions
    /// Re-check every 2 s while the pane is open, so a switch flipped in System Settings shows up at once.
    var pollSeconds: Double? = 2

    var body: some View {
        Form {
            Section {
                ForEach(PermissionID.allCases) { id in
                    SettingRow(.permission(id)) {
                        PermissionRow(item: state.permissions?[id] ?? PermissionItem(id: id, state: .unknown),
                                      actions: permissions)
                    }
                }
            } header: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    PermissionsHeadline(report: state.permissions)
                    Spacer(minLength: 8)
                    SettingRow(.checkPermissions) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(Texts.checkedFooter(state.permissions?.checkedAt))
                                .font(.caption.weight(.regular))
                                .foregroundStyle(.secondary)
                            Button("Check Again") { permissions.refreshPermissions() }
                                .controlSize(.small)
                                .font(.callout.weight(.regular))
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = state.lastError {
                        Label(error, systemImage: "exclamationmark.octagon.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if SettingsVisibility.isVisible(.turnOffRootHelper, state: state) {
                        SettingRow(.turnOffRootHelper) {
                            HStack(alignment: .center, spacing: 12) {
                                Text(SettingsCatalog[.turnOffRootHelper].detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Button("Turn Off Root Helper", role: .destructive) { actions.unregisterRootDaemon() }
                                    .controlSize(.small)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .settingsFormStyle()
        .task(id: pollSeconds) {
            permissions.refreshPermissions()
            guard let pollSeconds else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(pollSeconds * 1_000_000_000))
                if Task.isCancelled { break }
                permissions.refreshPermissions()
            }
        }
    }
}

private struct PermissionsHeadline: View {
    let report: PermissionReport?
    var body: some View {
        let complete = report?.isComplete ?? false
        HStack(spacing: 6) {
            if complete {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            }
            Text(Texts.permissionsPaneHeadline(report))
        }
    }
}

struct PermissionRow: View {
    let item: PermissionItem
    let actions: any PermissionActions
    @State private var showingSteps = false

    var body: some View {
        let glyph = Texts.permissionGlyph(item.state)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: glyph.symbol)
                .font(.system(size: 17))
                .foregroundStyle(Self.color(glyph.tint))
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Texts.permissionTitle(item.id))
                Text(Texts.permissionStatusNote(item) ?? Texts.permissionWhy(item.id))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if Texts.permissionNeedsSteps(item) {
                if let button = Texts.permissionButton(item) {
                    Button(button.label) { actions.fix(item.id) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                }
                Button {
                    showingSteps.toggle()
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless)
                .help("How to set up \(Texts.permissionTitle(item.id))")
                .accessibilityLabel("How to set up \(Texts.permissionTitle(item.id))")
                .popover(isPresented: $showingSteps, arrowEdge: .trailing) {
                    PermissionSteps(item: item, actions: actions)
                }
            } else {
                Text(Texts.permissionStateName(item.state))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Texts.permissionTitle(item.id)): \(Texts.permissionStateName(item.state))")
    }

    static func color(_ tint: PermissionGlyph.Tint) -> Color {
        switch tint {
        case .green: .green
        case .orange: .orange
        case .blue: .blue
        case .secondary: .secondary
        }
    }
}

/// The steps for one permission, in the row's info popover.
struct PermissionSteps: View {
    let item: PermissionItem
    let actions: any PermissionActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Texts.permissionTitle(item.id)).font(.headline)
                Spacer()
                Text(Texts.permissionStateName(item.state))
                    .font(.caption)
                    .foregroundStyle(item.state == .needsAction ? Color.orange : Color.secondary)
            }
            if let detail = item.detail {
                Text(detail)
                    .font(.caption).italic()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(Texts.permissionSteps(item).enumerated()), id: \.offset) { n, step in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(n + 1).")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .trailing)
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }
            }
            HStack(spacing: 8) {
                if let button = Texts.permissionButton(item) {
                    Button(button.label) { actions.fix(item.id) }
                        .buttonStyle(.borderedProminent)
                }
                if Texts.permissionShowsRevealButton(item) {
                    Button("Show in Finder") { actions.revealAppInFinder() }
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 320)
    }
}
