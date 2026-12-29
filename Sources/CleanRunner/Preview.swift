import CleanCore
import Foundation

// The user-facing Preview ("what would be removed") and the read-only "Show script" text.
// Every path here only reads: the scripts' --dry-run modes, the root helper's dryRun calls and
// `mo clean --dry-run`. Nothing is deleted, and OrbStack is never started, stopped or quit.

extension ScriptRunner {
    /// Arguments of a cleaner's script for its preview: the run's arguments with `--yes` and
    /// `--force` replaced by `--dry-run`. nil for cleaners without a user-level script.
    static func previewArguments(_ cleaner: CleanerID, settings: Settings, moleActive: Bool = false) -> [String]? {
        guard let kind = cleaner.descriptor?.kind else { return nil }
        switch kind {
        case .scriptAndRootHelper:
            // The root helper lists the model bundles itself (read-only dryRun call).
            return ["--dry-run", "--user-only"]
        case .script:
            guard let run = userScriptArguments(cleaner, settings: settings, moleActive: moleActive) else { return nil }
            return run.filter { $0 != "--yes" && $0 != "--force" } + ["--dry-run"]
        case .rootHelper, .mole, .trash, .systemLeftovers, .customFolder, .customCommand:
            return nil
        }
    }

    /// The last "Would free: about 3.5 GB (3670016 KB)" line of a script's preview.
    /// "Would free: unknown" gives nil bytes.
    static func parseWouldFree(_ lines: [String]) -> (bytes: Int64?, bound: PreviewBound)? {
        for line in lines.reversed() {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("Would free:") else { continue }
            let rest = t.dropFirst("Would free:".count).trimmingCharacters(in: .whitespaces)
            let bound: PreviewBound = rest.hasPrefix("at least") ? .atLeast : rest.hasPrefix("up to") ? .atMost : .about
            guard let open = rest.lastIndex(of: "("), rest.hasSuffix(" KB)"),
                  let kb = Int64(rest[rest.index(after: open)...].dropLast(4).trimmingCharacters(in: .whitespaces))
            else { return (nil, bound) }
            return (max(0, kb) * 1024, bound)
        }
        return nil
    }

    public func preview(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        let start = Date()
        var result: PreviewResult
        if isRunningAsRoot() {
            result = PreviewResult(cleaner: cleaner, outcome: .failed("refusing to run as root"), bytes: nil)
        } else {
            let kind = cleaner.descriptor?.kind
            if kind != .mole, CleanerRegistry.entirelyLeftToMole(cleaner, settings: settings, moleInstalled: moleActive(settings)) {
                onOutput(Self.moleHandlesLine(cleaner, settings: settings))
                result = PreviewResult(cleaner: cleaner, outcome: .success, bytes: 0, leftToMole: true)
            } else {
                if let line = Self.handOverLine(cleaner, settings: settings, moleActive: moleActive(settings)) { onOutput(line) }
                switch kind {
                case .script:
                    result = await previewUserScript(cleaner, settings: settings, timeout: configuration.previewTimeout, onOutput: onOutput)
                case .scriptAndRootHelper:
                    result = await previewAppleAI(settings: settings, onOutput: onOutput)
                case .rootHelper:
                    result = await previewPowerlog(onOutput: onOutput)
                case .mole:
                    result = await previewMole(settings: settings, onOutput: onOutput)
                case .trash:
                    result = previewTrash(settings: settings, onOutput: onOutput)
                case .systemLeftovers:
                    result = await previewSystemLeftovers(settings: settings, onOutput: onOutput)
                case .customFolder, .customCommand:
                    if let custom = settings.custom(cleaner) {
                        result = kind == .customFolder
                            ? previewCustomFolder(custom, settings: settings, onOutput: onOutput)
                            : await previewCustomCommand(custom, onOutput: onOutput)
                    } else {
                        result = PreviewResult(cleaner: cleaner, outcome: .failed("unknown cleaner"), bytes: nil)
                    }
                case nil:
                    result = PreviewResult(cleaner: cleaner, outcome: .failed("unknown cleaner"), bytes: nil)
                }
            }
        }
        result.seconds = Date().timeIntervalSince(start)
        return result
    }

    func previewUserScript(_ cleaner: CleanerID, settings: Settings, timeout: TimeInterval,
                           onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        let script = scriptURL(cleaner)
        guard FileManager.default.fileExists(atPath: script.path) else {
            return PreviewResult(cleaner: cleaner, outcome: .failed("script missing"), bytes: nil)
        }
        guard let args = Self.previewArguments(cleaner, settings: settings, moleActive: moleActive(settings)) else {
            return PreviewResult(cleaner: cleaner, outcome: .failed("no preview"), bytes: nil)
        }
        if cleaner == .pnpm, findExecutable("pnpm") == nil {
            onOutput("pnpm is not installed, so there is nothing to remove.")
            return PreviewResult(cleaner: cleaner, outcome: .success, bytes: 0)
        }
        let (exe, interpArgs) = Self.interpreter(for: script)
        onOutput("==> \(Self.scriptNames[cleaner]!) \(args.joined(separator: " "))")
        let spec = ChildProcess.Spec(executable: exe, arguments: interpArgs + [script.path] + args,
                                     environment: childEnvironment, currentDirectory: home,
                                     timeout: timeout, killGrace: configuration.killGrace)
        let box = LinesBox()
        let child = await ChildProcess.run(spec) { line in
            box.append(line)
            onOutput(line)
        }
        let parsed = Self.parseWouldFree(box.lines)
        switch child.exit {
        case .exited(let code) where code == 0 || parsed != nil:
            if code != 0 { onOutput("The script reported a problem (exit code \(code)); see the lines above.") }
            return PreviewResult(cleaner: cleaner, outcome: .success, bytes: parsed?.bytes, bound: parsed?.bound ?? .about)
        case .exited(let code):
            return PreviewResult(cleaner: cleaner, outcome: .failed("exit code \(code)" + (child.lastLine.map { ": \($0)" } ?? "")), bytes: nil)
        case .signaled(let sig):
            return PreviewResult(cleaner: cleaner, outcome: .failed("killed by signal \(sig)"), bytes: nil)
        case .timedOut:
            return PreviewResult(cleaner: cleaner, outcome: .failed("timed out"), bytes: nil)
        case .launchFailed(let why):
            return PreviewResult(cleaner: cleaner, outcome: .failed(why), bytes: nil)
        }
    }

    private func previewAppleAI(settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        let user = await previewUserScript(.appleAI, settings: settings, timeout: configuration.previewTimeout, onOutput: onOutput)
        guard settings.appleAIIncludeModelBundles else {
            onOutput("System model bundles are kept: their setting is off (Settings › Apple AI Data).")
            return user
        }
        guard configuration.modelBundlesRemovable() else {
            onOutput("")
            onOutput(Self.bundlesProtectedLine)
            return user
        }
        onOutput("")
        switch await root.status() {
        case .notRegistered, .requiresApproval:
            onOutput("System model bundles: not listed. The root helper is not enabled, so a clean would skip them.")
            return user
        case .unreachable:
            onOutput("System model bundles: not listed. The root helper is not responding.")
            return user
        case .enabled:
            onOutput("==> System model bundles (root helper, size only)")
            switch await root.cleanAppleAIAssets(dryRun: true) {
            case .failure(let error):
                onOutput(error.message)
                return user
            case .success(let r):
                for line in r.output.split(separator: "\n").map(String.init) where !line.isEmpty { onOutput(line) }
                onOutput("Model bundles a clean would remove: \(LogBytes.human(r.bytes))")
                guard user.outcome == .success else { return user }
                var combined = user
                combined.bytes = (user.bytes ?? 0) + max(0, r.bytes)
                return combined
            }
        }
    }

    private func previewPowerlog(onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        switch await root.status() {
        case .notRegistered, .requiresApproval:
            onOutput("The power log is only readable by root. Enable the root helper (Settings › Permissions) to see its size.")
            return PreviewResult(cleaner: .powerlog, outcome: .skipped("root daemon not enabled"), bytes: nil)
        case .unreachable:
            onOutput("The root helper is not responding.")
            return PreviewResult(cleaner: .powerlog, outcome: .failed("root daemon unreachable"), bytes: nil)
        case .enabled:
            onOutput("==> Power log (root helper, size only)")
            switch await root.cleanPowerlog(dryRun: true, force: false) {
            case .failure(let error):
                onOutput(error.message)
                return PreviewResult(cleaner: .powerlog, outcome: .failed(error == .timedOut ? "timed out" : "root daemon error"), bytes: nil)
            case .success(let r):
                for line in r.output.split(separator: "\n").map(String.init) where !line.isEmpty { onOutput(line) }
                if r.exitCode != 0 {
                    return PreviewResult(cleaner: .powerlog, outcome: .failed("exit code \(r.exitCode)"), bytes: nil)
                }
                if r.bytes > 0 {
                    onOutput("A clean would remove the database and its WAL/SHM files, then restart PerfPowerServices.")
                }
                return PreviewResult(cleaner: .powerlog, outcome: .success, bytes: max(0, r.bytes))
            }
        }
    }

    // MARK: - Show script

    /// What a built-in step runs, for the read-only viewer. Reads the embedded script; never runs anything.
    public func script(_ cleaner: CleanerID, settings: Settings) -> CleanerScript {
        Self.script(cleaner, settings: settings, scriptsDirectory: scriptsDirectory,
                    moleExecutable: moleExecutable(), home: home)
    }

    static func script(_ cleaner: CleanerID, settings: Settings, scriptsDirectory: URL,
                       moleExecutable: String?, home: String) -> CleanerScript {
        var s = baseScript(cleaner, settings: settings, scriptsDirectory: scriptsDirectory,
                           moleExecutable: moleExecutable, home: home)
        let toMole = CleanerRegistry.pilesLeftToMole(cleaner, settings: settings, moleInstalled: moleExecutable != nil)
        if !toMole.isEmpty {
            s.summary += " Mole is on, so this step leaves " + toMole.map { $0.title.lowercased() }.joined(separator: ", ")
                + " to Mole (one owner per pile)."
        }
        return s
    }

    static func baseScript(_ cleaner: CleanerID, settings: Settings, scriptsDirectory: URL,
                           moleExecutable: String?, home: String) -> CleanerScript {
        func text(_ name: String) -> String {
            (try? String(contentsOf: scriptsDirectory.appendingPathComponent(name), encoding: .utf8))
                ?? "\(name) is missing from this copy of the app."
        }
        switch cleaner {
        case .powerlog:
            let name = scriptNames[.powerlog]!
            return CleanerScript(
                cleaner: cleaner,
                summary: "Runs as root inside the root helper, which follows this script step by step: it removes the power log database only when it is larger than 1 GB, then restarts PerfPowerServices. The helper accepts no paths or commands from the app.",
                command: "root helper: cleanPowerlog (only when larger than 1 GB)",
                fileName: name, text: text(name))
        case .appleAI:
            let name = scriptNames[.appleAI]!
            let args = userScriptArguments(.appleAI, settings: settings) ?? []
            var command = "\(name) \(args.joined(separator: " "))"
            var summary = "Runs as you. Removes the Siri and Apple Intelligence history and caches in ~/Library that this script lists."
            if settings.appleAIIncludeModelBundles {
                command += "\nroot helper: cleanAppleAIAssets (model bundles under /System/Library/AssetsV2)"
                summary += " The model bundles are removed by the root helper, with the same rules as the script's --assets part."
            } else {
                summary += " Model bundles are kept (their setting is off)."
            }
            return CleanerScript(cleaner: cleaner, summary: summary, command: command, fileName: name, text: text(name))
        case .pnpm:
            let name = scriptNames[.pnpm]!
            let args = userScriptArguments(.pnpm, settings: settings) ?? []
            return CleanerScript(
                cleaner: cleaner,
                summary: settings.pnpmKeepStore
                    ? "Runs as you, from your home folder. Keeps the package store: prunes what no project uses and clears pnpm's caches."
                    : "Runs as you, from your home folder. Prunes the pnpm store, clears its caches, then deletes the store and cache folders (--all); packages are downloaded again when needed.",
                command: "\(name) \(args.joined(separator: " "))", fileName: name, text: text(name))
        case .orbstack:
            let name = scriptNames[.orbstack]!
            let args = userScriptArguments(.orbstack, settings: settings) ?? []
            let summary = settings.orbMode == .prune
                ? "Runs as you. Prune mode: removes unused images, stopped containers, unused networks and the build cache; volumes and Linux machines are kept. OrbStack is started for this if it is stopped, and stopped again afterwards."
                : "Runs as you. Full reset: quits OrbStack, then deletes all its containers, images, build cache, volumes and Linux machines. OrbStack's settings are kept."
            return CleanerScript(cleaner: cleaner, summary: summary,
                                 command: "\(name) \(args.joined(separator: " "))", fileName: name, text: text(name))
        case .xcode, .homebrew, .docker:
            let name = scriptNames[cleaner]!
            let args = userScriptArguments(cleaner, settings: settings, moleActive: moleExecutable != nil
                                           && settings.enabledCleaners.contains(.mole)) ?? []
            let summary: String
            switch cleaner {
            case .xcode:
                let keep = settings.xcodeKeepDerivedDays > 0 ? " (keeping that of projects built in the last \(settings.xcodeKeepDerivedDays) days)" : ""
                summary = "Runs as you. Removes derived data\(keep), deletes unavailable simulators with xcrun simctl, removes device support for all but the two newest OS versions (and none used in the last 90 days), and clears simulator caches while no simulator runs. Archives are never touched."
            case .homebrew:
                let prune = settings.brewPruneDays > 0
                    ? "--prune=\(settings.brewPruneDays): downloads older than \(settings.brewPruneDays) days"
                    : "--prune=all: every cached download"
                summary = "Runs as you. Uses Homebrew's own brew cleanup \(prune), and old versions of formulae and casks. Installed versions are kept."
            default:
                summary = "Runs as you, only while Docker Desktop is already running (it is never started), and only against Docker Desktop's own engine. Removes unused images, stopped containers, unused networks and the build cache; volumes are never touched."
            }
            return CleanerScript(cleaner: cleaner, summary: summary,
                                 command: "\(name) \(args.joined(separator: " "))", fileName: name, text: text(name))
        case .systemLeftovers:
            return systemLeftoversScript(settings)
        case .trash:
            let days = settings.trashMinAgeDays
            let lines = [
                "The Trash step is built into CleanMyMini and runs as you. It looks only at the",
                "items directly inside ~/.Trash (not at Trash folders on other disks).",
                "",
                "An item is removed only when it went to the Trash more than \(days) days ago.",
                "When it went there is read from the file system, never guessed:",
                "",
                "  - the date it was added to the Trash folder (APFS keeps it for every item",
                "    moved into a folder: NSURLAddedToDirectoryDateKey), and",
                "  - its status change time (ctime), which moving it to the Trash also sets.",
                "",
                "The later of the two counts, so an item touched since it was trashed waits",
                "longer. An item with neither date is kept. Each item is checked again just",
                "before it is removed; links are removed as links, never followed.",
                "",
                "Mole: with Leave the Trash alone off, Mole empties the whole Trash, so this step",
                "leaves it to Mole. With it on (the default) Mole keeps out of the Trash and this",
                "step removes only the old items.",
                "",
                "The preview lists the items that would go, oldest first, with their sizes.",
            ]
            return CleanerScript(cleaner: cleaner,
                                 summary: "Built in, runs as you. Removes only items that went to the Trash more than \(days) days ago.",
                                 command: "built in: remove items in ~/.Trash trashed more than \(days) days ago",
                                 fileName: nil, text: lines.joined(separator: "\n") + "\n")
        case .mole:
            let exe = moleExecutable ?? "mo"
            let args = moleArguments(dryRun: false).joined(separator: " ")
            // Shown with "~" for the home folder; the file gets the full path.
            let guardian = MoleTrashGuard(home: "~", moleBaseScript: nil)
            var lines = [
                "Mole is a separate tool; CleanMyMini runs your installed copy with a fixed command line:",
                "",
                "    \(exe) \(args)",
                "",
                "It runs as you, without a terminal (so Mole skips its sudo-only section), with only",
                "PATH, HOME, USER, LANG and TMPDIR set, plus NO_COLOR=1 and TERM=dumb.",
                "No other arguments are ever added.",
                "",
            ]
            if settings.moleLeaveTrash {
                lines += [
                    "Leave the Trash alone is on. Mole has no option for it, so just before the run",
                    "CleanMyMini adds these two lines to \(guardian.whitelistPath):",
                    "",
                    "    \(MoleTrashGuard.entryComment)",
                    "    \(guardian.trashPath)",
                    "",
                    "and removes exactly those lines right after the run. Your own lines are never",
                    "changed. Without a whitelist file, one is created for the run with Mole's",
                    "default entries and deleted afterwards. If the entry cannot be written and",
                    "checked, Mole is not run.",
                ]
            } else {
                lines += ["Leave the Trash alone is off: Mole empties the Trash when it runs."]
            }
            let keep = MoleKeepPaths.cleaned(settings.moleKeepPaths)
            if !keep.isEmpty {
                lines += ["", "Your keep list (Settings › Mole) is added the same way, one entry per path, and removed",
                          "right after the run:", ""] + keep.map { "    \($0)" }
            }
            lines += ["", "When Xcode is open, Mole skips derived data and device support. Then the Xcode step",
                      "removes them in that clean and they are added to the whitelist the same way, so",
                      "they still have one owner."]
            lines += ["", "The preview uses \(exe) clean --dry-run, with the same Trash protection."]
            return CleanerScript(
                cleaner: cleaner,
                summary: "Runs your installed Mole as you. The command line is fixed; only the Trash protection changes around it.",
                command: "\(exe) \(args)", fileName: nil, text: lines.joined(separator: "\n") + "\n")
        default:
            if let custom = settings.custom(cleaner) { return customScript(custom) }
            return CleanerScript(cleaner: cleaner, summary: "This version of CleanMyMini does not know this cleaner, so it never runs.",
                                 command: "", fileName: nil, text: "")
        }
    }
}

extension LogBytes {
    /// Decimal units, as the rest of the app shows sizes (`ByteSize`): "4.2 GB", "240 MB".
    static func human(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b >= ByteSize.gb { return String(format: "%.1f GB", b / ByteSize.gb) }
        return String(format: "%.0f MB", b / ByteSize.mb)
    }
}
