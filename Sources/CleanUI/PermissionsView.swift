import SwiftUI
import CleanCore

/// The Permissions window: one row per PermissionID with why, where to go, and the button that goes there.
/// No Form or ScrollView, so ImageRenderer can draw it for snapshots.
public struct PermissionsView: View {
    let state: AppState
    let actions: any PermissionActions
    /// Re-check every 2 s while the window is open, so a switch flipped in System Settings shows up at once.
    var pollSeconds: Double?

    public init(state: AppState, actions: any PermissionActions, pollSeconds: Double? = 2) {
        self.state = state
        self.actions = actions
        self.pollSeconds = pollSeconds
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headline
            VStack(spacing: 0) {
                ForEach(PermissionID.allCases) { id in
                    PermissionRow(item: state.permissions?[id] ?? PermissionItem(id: id, state: .unknown),
                                  actions: actions)
                    if id != PermissionID.allCases.last { Divider().padding(.leading, 36) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            if let error = state.lastError {
                Notice(systemImage: "exclamationmark.octagon", tint: .red, text: error) { EmptyView() }
            }
            footer
        }
        .padding(16)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: pollSeconds) {
            actions.refreshPermissions()
            guard let pollSeconds else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(pollSeconds * 1_000_000_000))
                if Task.isCancelled { break }
                actions.refreshPermissions()
            }
        }
    }

    private var headline: some View {
        let complete = state.permissions?.isComplete ?? false
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            if complete {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            }
            Text(Texts.permissionsHeadline(state.permissions))
                .font(complete ? .headline : .callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            Text(Texts.checkedFooter(state.permissions?.checkedAt))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Check again") { actions.refreshPermissions() }
                .controlSize(.small)
        }
    }
}

struct PermissionRow: View {
    let item: PermissionItem
    let actions: any PermissionActions

    var body: some View {
        let glyph = Texts.permissionGlyph(item.state)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: glyph.symbol)
                .font(.system(size: 16))
                .foregroundStyle(Self.color(glyph.tint))
                .frame(width: 18)
                .accessibilityLabel(Texts.permissionStateName(item.state))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Texts.permissionTitle(item.id)).font(.callout.weight(.semibold))
                    Spacer()
                    Text(Texts.permissionStateName(item.state))
                        .font(.caption)
                        .foregroundStyle(item.state == .needsAction ? Color.orange : Color.secondary)
                }
                Text(Texts.permissionWhy(item.id))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = Texts.permissionStatusNote(item) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if Texts.permissionNeedsSteps(item) {
                    if let detail = item.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .italic()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    steps
                    buttons
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(Texts.permissionSteps(item).enumerated()), id: \.offset) { n, step in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(n + 1).")
                        .monospacedDigit()
                        .frame(width: 14, alignment: .trailing)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
            }
        }
        .padding(.top, 2)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if let button = Texts.permissionButton(item) {
                Button(button.label) { actions.fix(item.id) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            if Texts.permissionShowsRevealButton(item) {
                Button("Show in Finder") { actions.revealAppInFinder() }
                    .controlSize(.small)
            }
        }
        .padding(.top, 2)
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
