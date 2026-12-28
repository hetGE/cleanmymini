import AppIntents
import Foundation
import CleanCore
import CleanEngine

// Shortcuts actions (App Intents). They run inside the app and go through `ControlService`, the
// same path as the `cleanmymini` command: same rules, a busy tool is skipped or waited for (never a
// question), and the history says "Shortcut". The metadata Shortcuts reads
// (Contents/Resources/Metadata.appintents) is made by tools/build-app.sh.

enum CleanerSelection: String, AppEnum {
    case all
    case chosen

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Cleaners"
    static let caseDisplayRepresentations: [CleanerSelection: DisplayRepresentation] = [
        .all: "All that are on",
        .chosen: "Chosen ones",
    ]
}

enum BusyChoice: String, AppEnum {
    case skip
    case wait

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "When a Tool Is Busy"
    static let caseDisplayRepresentations: [BusyChoice: DisplayRepresentation] = [
        .skip: "Skip busy ones",
        .wait: "Wait up to 10 minutes",
    ]
}

/// One of CleanMyMini's cleaners, by its registry id.
struct CleanerEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Cleaner"
    static let defaultQuery = CleanerEntityQuery()

    var id: String
    var title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct CleanerEntityQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [CleanerEntity] {
        let all = Self.available()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    @MainActor
    func suggestedEntities() async throws -> [CleanerEntity] {
        Self.available()
    }

    /// The cleaners that are on and can run here, in run order.
    @MainActor
    static func available() -> [CleanerEntity] {
        let state = AppEnvironment.shared.state
        return CleanerID.allCases
            .filter { state.unavailable[$0] == nil && state.settings.enabledCleaners.contains($0) }
            .map { CleanerEntity(id: $0.rawValue, title: state.settings.custom($0)?.name ?? $0.title) }
    }
}

/// What Clean Now, Preview Clean and Get Last Clean return.
struct CleanReport: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Clean Report"

    @Property(title: "Summary")
    var summary: String

    @Property(title: "Bytes")
    var bytes: Int

    @Property(title: "Date")
    var date: Date?

    init() {
        summary = ""
        bytes = 0
        date = nil
    }

    init(_ outcome: ShortcutOutcome) {
        self.init()
        summary = outcome.summary
        bytes = Int(clamping: outcome.bytes)
        date = outcome.date
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(summary)") }
}

struct CleanMyMiniIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

struct CleanNowIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean Now"
    static let description = IntentDescription(
        "Cleans with CleanMyMini now, by the app's own rules. A busy tool is skipped (or waited for), never asked about.",
        categoryName: "Cleaning")

    @Parameter(title: "Cleaners", default: .all)
    var which: CleanerSelection

    @Parameter(title: "Chosen Cleaners")
    var chosen: [CleanerEntity]?

    @Parameter(title: "When a Tool Is Busy", default: .skip)
    var whenBusy: BusyChoice

    static var parameterSummary: some ParameterSummary {
        When(\.$which, .equalTo, .chosen) {
            Summary("Clean \(\.$chosen), \(\.$whenBusy)") {
                \.$which
            }
        } otherwise: {
            Summary("Clean \(\.$which), \(\.$whenBusy)")
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<CleanReport> & ProvidesDialog {
        let ids = which == .chosen ? (chosen ?? []).map(\.id) : nil
        if which == .chosen, ids?.isEmpty ?? true {
            throw CleanMyMiniIntentError(message: "Choose at least one cleaner.")
        }
        let outcome = await AppEnvironment.shared.control.shortcutClean(cleaners: ids, waitForBusy: whenBusy == .wait)
        if let error = outcome.error { throw CleanMyMiniIntentError(message: error) }
        return .result(value: CleanReport(outcome), dialog: "\(outcome.summary)")
    }
}

struct PreviewCleanIntent: AppIntent {
    static let title: LocalizedStringResource = "Preview Clean"
    static let description = IntentDescription(
        "Lists what a clean would remove and how much it would free. Nothing is deleted.",
        categoryName: "Cleaning")

    @Parameter(title: "Cleaners", default: .all)
    var which: CleanerSelection

    @Parameter(title: "Chosen Cleaners")
    var chosen: [CleanerEntity]?

    static var parameterSummary: some ParameterSummary {
        When(\.$which, .equalTo, .chosen) {
            Summary("Preview a clean of \(\.$chosen)") {
                \.$which
            }
        } otherwise: {
            Summary("Preview a clean of \(\.$which)")
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<CleanReport> & ProvidesDialog {
        let ids = which == .chosen ? (chosen ?? []).map(\.id) : nil
        if which == .chosen, ids?.isEmpty ?? true {
            throw CleanMyMiniIntentError(message: "Choose at least one cleaner.")
        }
        let outcome = await AppEnvironment.shared.control.shortcutPreview(cleaners: ids)
        if let error = outcome.error { throw CleanMyMiniIntentError(message: error) }
        return .result(value: CleanReport(outcome), dialog: "\(outcome.summary)")
    }
}

struct GetFreeSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Free Space"
    static let description = IntentDescription("The free space on the startup disk, read now.", categoryName: "Disk")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Measurement<UnitInformationStorage>> & ProvidesDialog {
        guard let disk = AppEnvironment.shared.control.shortcutFreeSpace() else {
            throw CleanMyMiniIntentError(message: "Could not read the free space.")
        }
        let value = Measurement(value: Double(disk.free), unit: UnitInformationStorage.bytes)
        let text = ByteCountFormatter.string(fromByteCount: disk.free, countStyle: .file)
        return .result(value: value, dialog: "\(text) free")
    }
}

struct GetLastCleanIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Last Clean"
    static let description = IntentDescription("When CleanMyMini last cleaned, what started it and what it freed.", categoryName: "Cleaning")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<CleanReport> & ProvidesDialog {
        let outcome = AppEnvironment.shared.control.shortcutLastClean()
        return .result(value: CleanReport(outcome), dialog: "\(outcome.summary)")
    }
}

struct CleanMyMiniShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CleanNowIntent(),
                    phrases: ["Clean my Mac with \(.applicationName)", "Clean up with \(.applicationName)"],
                    shortTitle: "Clean Now", systemImageName: "sparkles")
        AppShortcut(intent: PreviewCleanIntent(),
                    phrases: ["Preview a clean in \(.applicationName)", "What can \(.applicationName) free"],
                    shortTitle: "Preview Clean", systemImageName: "eye")
        AppShortcut(intent: GetFreeSpaceIntent(),
                    phrases: ["Free space in \(.applicationName)", "How much space is free in \(.applicationName)"],
                    shortTitle: "Free Space", systemImageName: "internaldrive")
        AppShortcut(intent: GetLastCleanIntent(),
                    phrases: ["Last clean in \(.applicationName)"],
                    shortTitle: "Last Clean", systemImageName: "clock.arrow.circlepath")
    }
}
