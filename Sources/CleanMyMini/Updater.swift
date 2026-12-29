import Foundation
import AppKit
import os
import CleanCore
import CleanUI
import CleanUpdate

/// What the updater keeps between launches (`CleanMyMini.updates.v1` in the app's defaults, the
/// dry-run suite in a dry run). Every key is optional.
struct UpdaterRecord: Codable, Equatable {
    var lastAttempt: Date?
    /// The last check that got an answer (also "no information").
    var lastChecked: Date?
    var failures: Int = 0
    var rateLimitedUntil: Date?
    var cache: FeedCache?
    var offer: ReleaseOffer?
    var skippedVersion: String?
    var notifiedVersion: String?
    var laterUntil: Date?

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastAttempt = try? c.decodeIfPresent(Date.self, forKey: .lastAttempt)
        lastChecked = try? c.decodeIfPresent(Date.self, forKey: .lastChecked)
        failures = (try? c.decodeIfPresent(Int.self, forKey: .failures)) ?? 0
        rateLimitedUntil = try? c.decodeIfPresent(Date.self, forKey: .rateLimitedUntil)
        cache = try? c.decodeIfPresent(FeedCache.self, forKey: .cache)
        offer = try? c.decodeIfPresent(ReleaseOffer.self, forKey: .offer)
        skippedVersion = try? c.decodeIfPresent(String.self, forKey: .skippedVersion)
        notifiedVersion = try? c.decodeIfPresent(String.self, forKey: .notifiedVersion)
        laterUntil = try? c.decodeIfPresent(Date.self, forKey: .laterUntil)
    }
}

/// Checks GitHub for a newer release, offers it, and installs it in one click after verifying it
/// (CleanUpdate does the work). Writes `state.update` and `state.whatsNew`.
@MainActor
final class Updater: UpdateActions {
    static let recordKey = "CleanMyMini.updates.v1"
    static let lastLaunchedKey = "CleanMyMini.lastLaunchedVersion"
    /// Hidden default: also offer pre-releases (`defaults write com.hetge.CleanMyMini updatesIncludePrereleases -bool YES`).
    static let prereleaseKey = "updatesIncludePrereleases"

    private let state: AppState
    private let options: LaunchOptions
    private let defaults: UserDefaults
    private let notifier: Notifying
    private let trace: (String) -> Void
    private let source: UpdateSource
    private let running: SemanticVersion
    /// The version in Info.plist (what "What's new" shows).
    private let bundleVersion: SemanticVersion?
    private let appURL = Bundle.main.bundleURL
    private var record: UpdaterRecord
    private var timer: Timer?
    private var checking = false
    private var installTask: Task<Void, Never>?
    /// Why this copy cannot replace itself (location, development build), and why the offered
    /// release can only be opened on its page; the interface shows the first that applies.
    private var placeRefusal: String?
    private var offerRefusal: String?
    private func updateOneClick() { state.update.oneClickUnavailable = placeRefusal ?? offerRefusal }
    /// Opens the "What's new" window (set by the app once the windows exist).
    var showWhatsNewWindow: () -> Void = {}
    /// Called on the first launch of a newer version, after the What's new decision (re-check the root helper).
    var onFirstLaunchOfNewVersion: () -> Void = {}
    /// The engine's own view (a remote clean starting or waiting, a run between steps).
    var appIsBusy: () -> Bool = { false }
    /// Holds (true) or releases (false) every clean and preview while the bundle is swapped (0.9).
    var holdCleaning: (Bool) -> Void = { _ in }
    /// The welcome opens at this launch (set before `start()`): What's new then stays closed.
    var welcomeOpensAtLaunch = false

    init(state: AppState, options: LaunchOptions, defaults: UserDefaults, notifier: Notifying, trace: @escaping (String) -> Void) {
        self.state = state
        self.options = options
        self.defaults = defaults
        self.notifier = notifier
        self.trace = trace
        let info = Bundle.main.infoDictionary ?? [:]
        let plistVersion = (info["CFBundleShortVersionString"] as? String).flatMap(SemanticVersion.init)
        bundleVersion = plistVersion
        running = options.updateCurrentVersion.flatMap(SemanticVersion.init) ?? plistVersion ?? SemanticVersion(0, 0, 0)
        if options.dryRun, let raw = options.updateFeed {
            if let local = UpdateSource.local(raw) {
                source = local
            } else {
                trace("update: --update-feed \(raw) is not a file or http://127.0.0.1:<port>/ address; using GitHub")
                source = .github()
            }
        } else {
            source = .github(includePrereleases: defaults.bool(forKey: Self.prereleaseKey))
        }
        if let data = defaults.data(forKey: Self.recordKey), let r = try? JSONDecoder().decode(UpdaterRecord.self, from: data) {
            record = r
        } else {
            record = UpdaterRecord()
        }
        // A cached response for another feed (a dry run pointed elsewhere) is not used.
        if record.cache?.feedURL != source.feedURL.absoluteString { record.cache = nil }
    }

    private var includePrereleases: Bool { !source.isLocal && defaults.bool(forKey: Self.prereleaseKey) }

    private var configuration: URLSessionConfiguration { UpdateHTTP.configuration(appVersion: running.description) }

    // MARK: Start

    func start() {
        state.update.currentVersion = running.description
        state.update.lastChecked = record.lastChecked
        // An offer kept from an earlier launch, unless this copy is already that new.
        if let offer = record.offer, let v = SemanticVersion(offer.version), running < v {
            if offer.zipName.isEmpty { offerRefusal = "This release can only be downloaded from its page." }
            publish(offer: offer)
            state.update.check = .available
        } else {
            record.offer = nil
        }
        state.update.laterUntil = record.laterUntil
        trace("update: running \(running)\(options.updateCurrentVersion != nil ? " (pretend)" : ""), feed \(source.feedURL.absoluteString), last checked \(record.lastChecked.map { "\($0)" } ?? "never")")
        decideWhatsNew()
        refreshOneClick()
        // Check at launch (unless checked in the last hour), then whenever the schedule says so.
        let t = Timer(timeInterval: 15 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(atLaunch: false) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + (options.dryRun ? 1 : 10)) { [weak self] in self?.tick(atLaunch: true) }
        if options.updateCheckNow {
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter) { [weak self] in self?.checkForUpdates() }
        }
    }

    /// Whether this copy may replace itself (location, development build). Off the main thread:
    /// reading the signature takes a moment.
    private func refreshOneClick() {
        let app = appURL
        let home = FileManager.default.homeDirectoryForCurrentUser
        let anyLocation = options.dryRun && options.updateAllowAnyLocation
        Task {
            let refusal = await Task.detached {
                InstallPlace.refusal(for: app, home: home, anyLocation: anyLocation, allowDevelopmentBuild: anyLocation)
            }.value
            self.placeRefusal = refusal?.description
            self.updateOneClick()
            self.trace("update: one-click \(refusal.map { "unavailable: \($0.description)" } ?? "available") for \(app.path)")
        }
    }

    private func tick(atLaunch: Bool) {
        postPendingNotification()
        guard state.settings.checkForUpdates, !checking, !state.update.isInstalling else { return }
        let now = Date()
        var due = CheckSchedule.next(lastAttempt: record.lastAttempt, failures: record.failures,
                                     rateLimitedUntil: record.rateLimitedUntil, now: now)
        if atLaunch, record.failures == 0, let last = record.lastAttempt, now.timeIntervalSince(last) > 3600 || last > now {
            due = max(now, record.rateLimitedUntil ?? now)
        }
        // A dry run with a test feed checks at every launch.
        if atLaunch, options.dryRun, options.updateFeed != nil { due = now }
        guard due <= now else { return }
        runCheck(userInitiated: false)
    }

    // MARK: Checking

    func checkForUpdates() {
        guard !checking else { return }
        runCheck(userInitiated: true)
    }

    private func runCheck(userInitiated: Bool) {
        if !userInitiated, let until = record.rateLimitedUntil, until > Date() { return }
        checking = true
        let previous = state.update.check
        state.update.check = .checking
        let checker = UpdateChecker(source: source, configuration: configuration, current: running,
                                    includePrereleases: includePrereleases)
        let cache = record.cache
        Task {
            let (result, newCache) = await checker.check(cache: cache)
            self.finishCheck(result, cache: newCache, userInitiated: userInitiated, previous: previous)
        }
    }

    private func finishCheck(_ result: CheckResult, cache: FeedCache?, userInitiated: Bool, previous: UpdateStatus.Check) {
        checking = false
        let now = Date()
        record.lastAttempt = now
        record.cache = cache
        switch result {
        case .verdict(let verdict):
            record.failures = 0
            record.rateLimitedUntil = nil
            record.lastChecked = now
            state.update.lastChecked = now
            switch verdict {
            case .offer(let offer):
                if record.offer?.version != offer.version {
                    record.laterUntil = nil
                    state.update.laterUntil = nil
                    if case .failed = state.update.install { state.update.install = .idle }
                }
                record.offer = offer
                offerRefusal = nil
                updateOneClick()
                publish(offer: offer)
                state.update.check = .available
                trace("update: \(offer.version) is available (\(offer.zipName), \(offer.zipSize) bytes)")
                postPendingNotification()
                scheduleAutoInstall()
            case .pageOnly(let version, let page, let reason):
                // Offered, but only as the release page.
                let offer = ReleaseOffer(version: version, title: "CleanMyMini \(version)", notes: "", pageURL: page, publishedAt: nil,
                                         zipName: "", zipURL: page, zipSize: 0, checksumURL: page, checksumSize: 0)
                record.offer = offer
                publish(offer: offer)
                offerRefusal = reason
                updateOneClick()
                state.update.check = .available
                trace("update: \(version) is available, release page only: \(reason)")
                postPendingNotification()
            case .upToDate(let latest):
                record.offer = nil
                state.update.offer = nil
                state.update.skipped = false
                state.update.check = .upToDate
                trace("update: up to date (latest \(latest ?? "none"))")
            }
        case .noInformation:
            // The repository has no public releases yet: nothing to say, no error.
            record.failures = 0
            record.lastChecked = now
            state.update.lastChecked = now
            state.update.check = userInitiated ? .couldNotCheck("No release information is published yet.") : (record.offer == nil ? .noInformation : .available)
            trace("update: no release information (404)")
        case .rateLimited(let until):
            record.failures += 1
            record.rateLimitedUntil = until
            state.update.check = userInitiated ? .couldNotCheck("GitHub asks to wait a while.") : quiet(previous)
            trace("update: rate limited until \(until.map { "\($0)" } ?? "later")")
        case .failed(let message):
            record.failures += 1
            state.update.check = userInitiated ? .couldNotCheck(message) : quiet(previous)
            trace("update: check failed: \(message) (failure \(record.failures))")
        }
        save()
    }

    /// After an automatic check that failed, the pane keeps what it said before.
    private func quiet(_ previous: UpdateStatus.Check) -> UpdateStatus.Check {
        if record.offer != nil { return .available }
        switch previous {
        case .checking, .couldNotCheck: return .never
        default: return previous
        }
    }

    private func publish(offer: ReleaseOffer) {
        let version = SemanticVersion(offer.version)
        state.update.offer = UpdateOfferInfo(
            version: offer.version, shortVersion: version?.short ?? offer.version,
            notes: ReleaseNotes.items(ReleaseNotes.displayText(offer.notes)), pageURL: offer.pageURL,
            publishedAt: offer.publishedAt)
        state.update.skipped = record.skippedVersion == offer.version
    }

    /// At most one notification per version, never for a skipped one, and not while a clean runs
    /// or asks (it waits for the next tick).
    private func postPendingNotification() {
        guard let offer = record.offer, record.notifiedVersion != offer.version, record.skippedVersion != offer.version else { return }
        guard !isBusy else { return }
        record.notifiedVersion = offer.version
        save()
        notifier.post(.updateAvailable(version: offer.version))
        trace("update: notified about \(offer.version)")
    }

    // MARK: UpdateActions

    func remindLater() {
        let until = Date().addingTimeInterval(24 * 3600)
        record.laterUntil = until
        state.update.laterUntil = until
        if case .failed = state.update.install { state.update.install = .idle }
        save()
        trace("update: later (until \(until))")
    }

    func skipUpdate() {
        guard let offer = record.offer else { return }
        record.skippedVersion = offer.version
        state.update.skipped = true
        if case .failed = state.update.install { state.update.install = .idle }
        save()
        trace("update: skipped \(offer.version)")
    }

    func openReleasePage() {
        let url = record.offer?.pageURL ?? source.releasesPage
        if options.dryRun && source.isLocal {
            trace("update: would open \(url.absoluteString) (dry run)")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func showWhatsNew() { showWhatsNewWindow() }

    private var isBusy: Bool {
        switch state.phase {
        case .cleaning, .asking: return true
        default: return state.previewInProgress || appIsBusy()
        }
    }

    func installUpdate() {
        guard let offer = record.offer, !offer.zipName.isEmpty, !state.update.isInstalling else { return }
        if isBusy {
            state.update.install = .failed("Update once CleanMyMini has finished cleaning or previewing.", notVerified: false)
            trace("update: refused while cleaning, previewing or asking")
            return
        }
        if options.dryRun {
            // A dry run changes nothing real: it installs only from a test feed, into a test copy
            // outside the Applications folders.
            let folder = appURL.deletingLastPathComponent().path
            if !source.isLocal || InstallPlace.normalFolders(home: FileManager.default.homeDirectoryForCurrentUser).contains(folder) {
                state.update.install = .failed("Dry run: an update installs only from a test feed (--update-feed) into a copy outside Applications.", notVerified: false)
                trace("update: dry run: not installing over \(appURL.path) from \(source.feedURL.absoluteString)")
                return
            }
        }
        if let why = state.update.oneClickUnavailable {
            trace("update: one-click unavailable (\(why)); opening the release page")
            openReleasePage()
            return
        }
        let anyLocation = options.dryRun && options.updateAllowAnyLocation
        if let refusal = InstallPlace.refusal(for: appURL, home: FileManager.default.homeDirectoryForCurrentUser,
                                              anyLocation: anyLocation, allowDevelopmentBuild: anyLocation) {
            placeRefusal = refusal.description
            updateOneClick()
            trace("update: refused: \(refusal.description); opening the release page")
            openReleasePage()
            return
        }
        trace("update: installing \(offer.version) over \(appURL.path) (pid \(getpid()))")
        let pipeline = UpdatePipeline(source: source, configuration: configuration)
        let running = self.running
        let app = appURL
        let delay = options.dryRun ? options.updateStepDelay : nil
        state.update.install = .working(step: "Downloading", fraction: 0)
        installTask = Task {
            do {
                let staged = try await pipeline.prepare(offer, running: running, installedApp: app) { step, fraction in
                    Task { @MainActor in self.show(step, fraction) }
                }
                if let delay { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                // A clean may have started meanwhile: never swap during one.
                var waited = 0
                while self.isBusy && waited < 3600 {
                    if waited == 0 { self.trace("update: verified; waiting for the clean to finish") }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    waited += 2
                }
                if self.isBusy {
                    pipeline.discard(staged)
                    throw UpdateFailure("CleanMyMini was busy for too long. Try again later.", notVerified: false)
                }
                self.trace("update: verified \(staged.version) (signature, team, notarisation, helper and command); installing")
                self.show(.installing, nil)
                // Nothing may start between the last check above and the relaunch.
                self.holdCleaning(true)
                do {
                    try await Task.detached { try pipeline.install(staged, over: app) }.value
                } catch {
                    self.holdCleaning(false)
                    throw error
                }
                self.trace("update: installed \(staged.version) at \(app.path)")
                self.relaunch()
            } catch let failure as UpdateFailure {
                self.state.update.install = .failed(failure.message, notVerified: failure.notVerified)
                self.trace("update: \(failure.notVerified ? "refused" : "failed"): \(failure.message)")
            } catch {
                self.state.update.install = .failed("\(error)", notVerified: false)
                self.trace("update: failed: \(error)")
            }
        }
    }

    private func show(_ step: UpdateStep, _ fraction: Double?) {
        guard state.update.isInstalling else { return }
        let text: String = switch step {
        case .downloading: "Downloading"
        case .checking: "Checking the download"
        case .verifying: "Verifying the signature"
        case .installing: "Installing"
        case .relaunching: "Restarting"
        }
        if case .working(let current, _) = state.update.install, current != text { trace("update: \(text.lowercased())") }
        state.update.install = .working(step: text, fraction: fraction)
    }

    /// Starts a waiter that opens the new copy once this process has quit, then quits.
    private func relaunch() {
        state.update.install = .relaunching
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.relaunchWhenIdle() }
    }

    /// The new copy is in place already; a clean that started meanwhile (Quit is refused during
    /// one) finishes first. Checked, spawned and quit in one main-thread turn, so nothing starts
    /// in between.
    private func relaunchWhenIdle() {
        if isBusy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.relaunchWhenIdle() }
            return
        }
        let command: [String]
        if options.dryRun {
            // The new copy at the same path, with the same test flags, minus the ones that made
            // this copy pretend or press Update.
            var args = Array(CommandLine.arguments.dropFirst())
            for flag in ["--update-current-version", "--update-auto-install", "--update-step-delay"] {
                if let i = args.firstIndex(of: flag) { args.removeSubrange(i...min(i + 1, args.count - 1)) }
            }
            args.removeAll { $0 == "--whats-new" || $0 == "--update-check-now" }
            command = Relauncher.directCommand(app: appURL, arguments: args)
        } else {
            command = Relauncher.openCommand(app: appURL)
        }
        do {
            let child = try Relauncher.spawn(waitingFor: getpid(), command: command)
            trace("update: relauncher pid \(child) waits for pid \(getpid()), then runs \(command.joined(separator: " "))")
        } catch {
            state.update.install = .failed("Installed. Open CleanMyMini again to finish.", notVerified: false)
            trace("update: relauncher failed: \(error)")
            return
        }
        NSApp.terminate(nil)
    }

    private func scheduleAutoInstall() {
        guard options.dryRun, let after = options.updateAutoInstall else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            self?.trace("update: pressing Update (--update-auto-install)")
            self?.installUpdate()
        }
    }

    // MARK: What's new

    /// The running version's CHANGELOG entry, and whether this is the first launch after an update.
    private func decideWhatsNew() {
        if let version = bundleVersion,
           let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
           let text = try? String(contentsOf: url, encoding: .utf8),
           let entry = ReleaseNotes.changelogEntry(text, version: version) {
            state.whatsNew = WhatsNew(version: version.description, title: entry.title, items: ReleaseNotes.items(entry.body))
        }
        let last = defaults.string(forKey: Self.lastLaunchedKey).flatMap(SemanticVersion.init)
        defaults.set(running.description, forKey: Self.lastLaunchedKey)
        let existingInstall = last != nil || !state.history.isEmpty
            || defaults.bool(forKey: WelcomeRules.legacyDoneKey) || defaults.bool(forKey: WelcomeRules.doneKey)
        let updated = last.map { $0 < running } ?? existingInstall
        // From 1.0 the welcome greets every Mac once; What's new is for updates after 1.0 only.
        let opens = WhatsNewRules.opensAtLaunch(lastLaunched: last, running: running, welcomeOpens: welcomeOpensAtLaunch)
            && state.whatsNew != nil
        let forced = options.whatsNew && !welcomeOpensAtLaunch
        trace("update: last launched \(last?.description ?? "never"), now \(running)\(updated ? " (first launch of this version)" : ""); what's new \(opens || forced ? "opens" : "stays closed")\(welcomeOpensAtLaunch ? " (welcome opens)" : "")")
        if updated { onFirstLaunchOfNewVersion() }
        if opens || forced {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.showWhatsNewWindow() }
        }
    }

    // MARK: Storage

    private func save() {
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.recordKey) }
    }
}
