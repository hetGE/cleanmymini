import Foundation

// The cleaners, described by data. The interface, the coordinator, history, settings and the
// status report iterate over `CleanerRegistry`; the runner looks up how a cleaner runs from its
// `kind`. Ids are stable strings, so an entry that is not known at compile time (0.5's
// user-defined cleaners) can be added without touching stored data.

/// Where a cleaner is listed (Settings groups and the welcome).
public enum CleanerGroup: String, Codable, Sendable, CaseIterable {
    case system          // macOS's own data
    case developer       // developer tools
    case other           // the Trash, Mole

    public var title: String {
        switch self {
        case .system: "System"
        case .developer: "Developer tools"
        case .other: "Other"
        }
    }
}

/// How a cleaner runs and previews. The runner switches over this, never over ids.
public enum CleanerKind: Equatable, Sendable {
    /// Only through the root helper (the power log).
    case rootHelper
    /// An embedded script run as the user, and the root helper for the model bundles (Apple AI).
    case scriptAndRootHelper(script: String)
    /// An embedded script run as the user: `--yes` to clean, `--dry-run` to preview.
    case script(String)
    /// Built into the app, run as the user (the Trash).
    case trash
    /// The third-party Mole CLI.
    case mole
}

/// What makes a cleaner "busy" (the app asks before cleaning it). Evaluated by `ActivityClassifier`.
public enum BusyRule: String, Equatable, Sendable {
    case none
    /// Containers running in OrbStack, or a docker command in flight.
    case orbStack
    /// A pnpm install, add, update… in flight.
    case pnpmInstall
    /// Any build, compile job or dev server (Mole deletes many developer caches).
    case anyBuild
    /// Xcode, xcodebuild or swift build compiling.
    case xcodeBuild
    /// A brew command running.
    case brewRunning
    /// Containers running in Docker Desktop, or a docker command in flight.
    case dockerDesktop
}

/// Whether Mole also removes a pile (see docs/DEVELOPMENT.md, "One owner per pile").
public enum MoleCoverage: Equatable, Sendable {
    /// Mole does not touch it: the app's step owns it.
    case no
    /// Mole removes it whenever it runs: while Mole is on, the app's step leaves it to Mole.
    case yes
    /// Mole removes it unless "Leave the Trash alone" keeps the Trash out of its runs.
    case unlessLeaveTrash
    /// Mole does part of it (a narrower command). The app's step keeps the pile; `note` says what
    /// Mole does, which finds nothing left when it runs after the app's step.
    case partly(String)
}

/// One pile of data a step removes: the unit of ownership between the app's steps and Mole.
public struct CleanerPile: Equatable, Sendable, Identifiable {
    /// Stable within its cleaner; also the script's `--skip <id>` name.
    public var id: String
    public var title: String
    /// What it covers: paths (with `~`) or commands. Two steps of one run never declare the same.
    public var claims: [String]
    public var mole: MoleCoverage
    public init(_ id: String, _ title: String, claims: [String], mole: MoleCoverage = .no) {
        self.id = id; self.title = title; self.claims = claims; self.mole = mole
    }

    /// Mole takes this pile in a run with these settings (when Mole runs at all).
    public func handledByMole(_ settings: Settings) -> Bool {
        switch mole {
        case .yes: true
        case .unlessLeaveTrash: !settings.moleLeaveTrash
        case .no, .partly: false
        }
    }
}

/// Everything the app knows about one cleaner.
public struct CleanerDescriptor: Sendable, Identifiable {
    public var id: CleanerID
    public var title: String
    /// Used in buttons and sentences ("Skip pnpm and OrbStack").
    public var shortName: String
    public var subtitle: String
    /// SF Symbol of its row.
    public var symbol: String
    public var group: CleanerGroup
    /// The tool it works on; nil for the macOS cleaners every Mac has.
    public var requiredTool: DevTool?
    /// Part of it runs as root through the root helper. Every other cleaner runs as the user.
    public var runsAsRoot: Bool
    public var kind: CleanerKind
    public var busy: BusyRule
    /// What a run removes, for the ownership check and the "Mole handles this" notes. Mole's own
    /// entry lists the piles it covers that an app step also declares.
    public var piles: [CleanerPile]
    /// On in a new install's default settings.
    public var onByDefault: Bool
    /// Turned on when an existing install first sees it (only Mole, which predates 0.4's rule).
    public var onForExistingInstalls: Bool
    /// Mentioned once to an existing install that gets it switched off.
    public var announceToExistingInstalls: Bool
    /// Its preview figure is a lower bound (Mole's dry run leaves some caches out).
    public var estimateIsLowerBound: Bool

    public init(id: CleanerID, title: String, shortName: String? = nil, subtitle: String, symbol: String,
                group: CleanerGroup, requiredTool: DevTool? = nil, runsAsRoot: Bool = false, kind: CleanerKind,
                busy: BusyRule = .none, piles: [CleanerPile] = [], onByDefault: Bool = true,
                onForExistingInstalls: Bool = false, announceToExistingInstalls: Bool = true,
                estimateIsLowerBound: Bool = false) {
        self.id = id; self.title = title; self.shortName = shortName ?? title; self.subtitle = subtitle
        self.symbol = symbol; self.group = group; self.requiredTool = requiredTool; self.runsAsRoot = runsAsRoot
        self.kind = kind; self.busy = busy; self.piles = piles; self.onByDefault = onByDefault
        self.onForExistingInstalls = onForExistingInstalls
        self.announceToExistingInstalls = announceToExistingInstalls
        self.estimateIsLowerBound = estimateIsLowerBound
    }

    /// The script file of a script-based cleaner.
    public var scriptName: String? {
        switch kind {
        case .script(let s), .scriptAndRootHelper(let s): s
        case .rootHelper, .trash, .mole: nil
        }
    }
}

public enum CleanerRegistry {
    /// The built-in cleaners, in run order: macOS data first, then developer tools (each tool's
    /// own commands), the Trash, and Mole last.
    public static let builtIn: [CleanerDescriptor] = [
        CleanerDescriptor(
            id: .powerlog, title: "Power log", subtitle: "macOS energy history database",
            symbol: "bolt.horizontal", group: .system, runsAsRoot: true, kind: .rootHelper,
            piles: [CleanerPile("powerlog", "Power log database",
                                claims: ["/private/var/db/powerlog/Library/BatteryLife"])],
            onForExistingInstalls: true),
        CleanerDescriptor(
            id: .appleAI, title: "Apple AI data", shortName: "Apple AI", subtitle: "Siri and model caches, model bundles",
            symbol: "sparkles", group: .system, runsAsRoot: true, kind: .scriptAndRootHelper(script: "clean-appleai.sh"),
            piles: [CleanerPile("caches", "Siri and Apple Intelligence caches",
                                claims: ["~/Library/Caches/com.apple.siri.*", "~/Library/Biome"]),
                    CleanerPile("bundles", "Model bundles", claims: ["/System/Library/AssetsV2"])],
            onForExistingInstalls: true),
        CleanerDescriptor(
            id: .xcode, title: "Xcode", subtitle: "Derived data, old simulators and device support",
            symbol: "hammer", group: .developer, requiredTool: .xcode, kind: .script("clean_xcode.sh"),
            busy: .xcodeBuild,
            piles: [
                CleanerPile("derived-data", "Derived data", claims: ["~/Library/Developer/Xcode/DerivedData"], mole: .yes),
                CleanerPile("unavailable-simulators", "Unavailable simulators",
                            claims: ["xcrun simctl delete unavailable"], mole: .yes),
                CleanerPile("device-support", "Old device support",
                            claims: ["~/Library/Developer/Xcode/iOS DeviceSupport", "~/Library/Developer/Xcode/watchOS DeviceSupport",
                                     "~/Library/Developer/Xcode/tvOS DeviceSupport", "~/Library/Developer/Xcode/visionOS DeviceSupport",
                                     "~/Library/Developer/Xcode/xrOS DeviceSupport"], mole: .yes),
                CleanerPile("simulator-caches", "Simulator caches",
                            claims: ["~/Library/Developer/CoreSimulator/Caches"], mole: .yes),
            ]),
        CleanerDescriptor(
            id: .homebrew, title: "Homebrew", subtitle: "Old versions and downloads",
            symbol: "mug", group: .developer, requiredTool: .homebrew, kind: .script("clean_brew.sh"),
            busy: .brewRunning,
            piles: [
                CleanerPile("cleanup", "Old versions and downloads",
                            claims: ["brew cleanup", "~/Library/Caches/Homebrew/downloads"], mole: .yes),
            ]),
        CleanerDescriptor(
            id: .pnpm, title: "pnpm store", shortName: "pnpm", subtitle: "Package store and caches",
            symbol: "shippingbox", group: .developer, requiredTool: .pnpm, kind: .script("clean_pnpm.sh"),
            busy: .pnpmInstall,
            piles: [CleanerPile("store", "Package store and cache",
                                claims: ["pnpm store prune", "~/Library/pnpm/store", "~/Library/Caches/pnpm"],
                                mole: .partly("pnpm store prune and the metadata cache"))],
            onForExistingInstalls: true),
        CleanerDescriptor(
            id: .orbstack, title: "OrbStack", subtitle: "Docker images and build cache",
            symbol: "cube.transparent", group: .developer, requiredTool: .orbstack, kind: .script("clean_orb.sh"),
            busy: .orbStack,
            piles: [CleanerPile("data", "Images, build cache (or everything, in a full reset)",
                                claims: ["~/Library/Group Containers/*.dev.orbstack/data"],
                                mole: .partly("build cache unused for 7 days and dangling images, while OrbStack runs"))],
            onForExistingInstalls: true),
        CleanerDescriptor(
            id: .docker, title: "Docker Desktop", shortName: "Docker", subtitle: "Unused images and build cache",
            symbol: "shippingbox.circle", group: .developer, requiredTool: .docker, kind: .script("clean_docker.sh"),
            busy: .dockerDesktop,
            piles: [
                CleanerPile("images", "Unused images, stopped containers, networks",
                            claims: ["docker system prune -af (Docker Desktop)"],
                            mole: .partly("dangling images only")),
                CleanerPile("build-cache", "Build cache",
                            claims: ["docker builder prune (Docker Desktop)"], mole: .yes),
            ]),
        CleanerDescriptor(
            id: .trash, title: "Trash", subtitle: "Items trashed a while ago",
            symbol: "trash", group: .other, kind: .trash,
            piles: [CleanerPile("trash", "Trash", claims: ["~/.Trash"], mole: .unlessLeaveTrash)],
            onByDefault: false),
        CleanerDescriptor(
            id: .mole, title: "Mole", subtitle: "App, browser and developer caches",
            symbol: "wand.and.sparkles", group: .other, requiredTool: .mole, kind: .mole, busy: .anyBuild,
            piles: [
                // Only what an app step also declares (see the ownership test).
                CleanerPile("derived-data", "Derived data", claims: ["~/Library/Developer/Xcode/DerivedData"], mole: .yes),
                CleanerPile("unavailable-simulators", "Unavailable simulators",
                            claims: ["xcrun simctl delete unavailable"], mole: .yes),
                CleanerPile("device-support", "Old device support",
                            claims: ["~/Library/Developer/Xcode/iOS DeviceSupport", "~/Library/Developer/Xcode/watchOS DeviceSupport",
                                     "~/Library/Developer/Xcode/tvOS DeviceSupport", "~/Library/Developer/Xcode/visionOS DeviceSupport",
                                     "~/Library/Developer/Xcode/xrOS DeviceSupport"], mole: .yes),
                CleanerPile("simulator-caches", "Simulator caches", claims: ["~/Library/Developer/CoreSimulator/Caches"], mole: .yes),
                CleanerPile("brew-cleanup", "Homebrew cleanup",
                            claims: ["brew cleanup", "~/Library/Caches/Homebrew/downloads"], mole: .yes),
                CleanerPile("docker-build-cache", "Docker build cache",
                            claims: ["docker builder prune (Docker Desktop)"], mole: .yes),
                CleanerPile("trash", "Trash", claims: ["~/.Trash"], mole: .unlessLeaveTrash),
            ],
            onForExistingInstalls: true, estimateIsLowerBound: true),
    ]

    private static let byID: [CleanerID: (Int, CleanerDescriptor)] =
        Dictionary(uniqueKeysWithValues: builtIn.enumerated().map { ($1.id, ($0, $1)) })

    public static subscript(id: CleanerID) -> CleanerDescriptor? { byID[id]?.1 }
    public static func index(of id: CleanerID) -> Int? { byID[id]?.0 }
    public static var ids: [CleanerID] { builtIn.map(\.id) }

    /// A new install's `enabledCleaners`.
    public static var defaultEnabled: Set<CleanerID> { Set(builtIn.filter(\.onByDefault).map(\.id)) }

    /// Cleaners of a group, in run order.
    public static func ids(in group: CleanerGroup) -> [CleanerID] { builtIn.filter { $0.group == group }.map(\.id) }

    /// Mole runs in a clean with these settings: it is on and installed.
    public static func moleActive(_ settings: Settings, moleInstalled: Bool) -> Bool {
        moleInstalled && settings.enabledCleaners.contains(.mole)
    }

    /// The piles of `cleaner` that it leaves to Mole in a clean with these settings ("Mole handles this").
    public static func pilesLeftToMole(_ cleaner: CleanerID, settings: Settings, moleInstalled: Bool) -> [CleanerPile] {
        guard cleaner != .mole, moleActive(settings, moleInstalled: moleInstalled),
              let d = self[cleaner] else { return [] }
        return d.piles.filter { $0.handledByMole(settings) }
    }

    /// Every pile of `cleaner` goes to Mole: the step has nothing left to do.
    public static func entirelyLeftToMole(_ cleaner: CleanerID, settings: Settings, moleInstalled: Bool) -> Bool {
        guard let d = self[cleaner], !d.piles.isEmpty else { return false }
        return pilesLeftToMole(cleaner, settings: settings, moleInstalled: moleInstalled).count == d.piles.count
    }

    /// Who removes each claim (path or command) in a clean of `enabled` cleaners with these
    /// settings: claim → owners. More than one owner is a conflict (checked by a test).
    public static func owners(settings: Settings, moleInstalled: Bool) -> [String: [CleanerID]] {
        let active = moleActive(settings, moleInstalled: moleInstalled)
        var out: [String: [CleanerID]] = [:]
        for d in builtIn where settings.enabledCleaners.contains(d.id) {
            if d.id == .mole && !active { continue }
            for pile in d.piles {
                if d.id == .mole {
                    guard pile.handledByMole(settings) else { continue }
                } else if active && pile.handledByMole(settings) {
                    continue
                }
                for claim in pile.claims { out[claim, default: []].append(d.id) }
            }
        }
        return out
    }
}
