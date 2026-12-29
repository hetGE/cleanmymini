# CleanMyMini — development notes

A macOS menu bar app (no Dock icon by default; see Settings > General > Show app in) that watches free disk space. When free space stays
under the threshold (5 GB by default) for two readings, it runs its cleaners in order:
power log, Apple AI data, System leftovers (1.1), Xcode, Homebrew, pnpm store, OrbStack, Docker Desktop,
Trash, the user's own cleaners, and last Mole (each only when its tool is installed; the Trash is opt-in). If a cleaner looks busy (running
containers or a docker command for OrbStack and Docker Desktop, a pnpm install, a brew command, an
Xcode or Swift build for Xcode, or for Mole any build: xcodebuild, swift-build, cargo, a
pnpm/npm/yarn install or build, a Next/Vite dev server…, possibly started by an agent), it asks first
and offers Clean everything / Skip busy / Not now. The popover shows each step as it runs.

### The cleaner registry

The cleaners are data: `CleanerRegistry.builtIn` (CleanCore `Registry.swift`) lists each one's id,
title, short name, subtitle, SF Symbol, group (System, Developer tools, Other), required tool, whether
part of it runs as root, how it runs and previews (`CleanerKind`: an embedded script with `--yes` /
`--dry-run`, script plus root helper, root helper only, built in, or Mole), its busy rule
(`BusyRule`, evaluated by `ActivityClassifier`), the piles it removes (for "one owner per pile"), and
its defaults. The order of the list is the run order. The popover, Settings, the welcome, the
coordinator, the log window, history and `--print-status` iterate over it; the runner switches over
`CleanerKind`, not over ids.

The user's own cleaners (0.5) are registry entries too: `CleanerRegistry.install(settings.customCleaners)`
(called when the coordinator loads or changes settings, and by `--print-status`) puts them after the
built-ins and before Mole, so everything that iterates `CleanerID.allCases` shows them. Their kind is
`.customFolder` or `.customCommand`, their group `.custom`, their busy rule `.processNames`; the runner
reads the cleaner itself from `Settings.customCleaners`, never from the registry. The registry is a
lock-protected snapshot (read from any thread).

`CleanerID` is a string (`"xcode"`), encoded exactly as the 0.1–0.3 enum was. An id the registry does
not know (a newer version's cleaner, or a user-defined one later) still decodes in settings and
history and round-trips; it is never run. Command-line flags take only known ids (`CleanerID(known:)`).
A cleaner's Settings row is `SettingID.cleaner(id)` (`cleaner` + the id with a capital letter);
ids without a row map to `cleanerOther`. Last logs are stored as `logs/<id>.json`.

**New cleaners and existing installs.** A new install's `Settings()` has every cleaner on except the
Trash (`onByDefault`); a cleaner whose tool is missing stays unavailable whatever the switch says, so
in effect a new install cleans with the tools it found. An install that existed before 0.4 is told
apart by its saved settings: their `knownCleaners` (saved since 0.1.x; a blob without it knew the
original four) lacks the new ids. The decoder turns those cleaners off (Mole, which predates this
rule, is still turned on, `onForExistingInstalls`) and puts them in `newCleanersNotice`. An install
that cleaned but never saved settings (history, nothing in defaults) gets the same through
`Coordinator.migrated` (`Settings.applyUpgradeDefaults`). The note "New: Xcode, Homebrew and Trash
cleaners. They are off until you turn them on." shows in the panel (Review… opens Settings) and at the
top of Settings › Cleaners and Developer Tools, for the announced cleaners that can run here and are
still off; Got it / the ✕ / switching one on clears it. Fixture tests decode 0.1, 0.2 and 0.3 blobs.

### One owner per pile

Mole (checked against Mole 1.78's installed scripts and a `mo clean --dry-run` on this Mac; it runs
as you without a terminal, so it skips its sudo-only section) already cleans some of what the
developer cleaners do:

| Pile | Mole removes it? | Owner in CleanMyMini |
|---|---|---|
| npm cache (`npm cache clean --force`, `~/.npm/_cacache`, `_logs`) | Yes | Mole (no app step) |
| pnpm | Partly: `pnpm store prune` and `~/Library/Caches/pnpm/metadata*` | pnpm step (it deletes the whole store and cache; Mole finds them already gone) |
| pip, uv, Bun, Yarn v1 caches | Yes (`pip3 cache purge`, `uv cache prune`, `bun pm cache rm`, `~/Library/Caches/Yarn`) | Mole (no app step) |
| Xcode derived data | Yes, all of it, only while Xcode and builds are not running | Mole when on, except in a clean that starts with Xcode open (below); else the Xcode step |
| Unavailable simulators (`xcrun simctl delete unavailable`) | Yes | Mole when on; else the Xcode step |
| Device support (`~/Library/Developer/Xcode/*DeviceSupport`) | Yes, keeps the two newest by date, only while Xcode, builds, tests and simulators are not running | Mole when on, except in a clean that starts with Xcode open; else the Xcode step |
| Simulator caches (`~/Library/Developer/CoreSimulator/Caches`) | Yes, while no simulator runs | Mole when on; else the Xcode step |
| Xcode Archives, available simulators | No (Mole only lists them) | Nobody: never removed |
| Homebrew (`brew cleanup`, `~/Library/Caches/Homebrew/downloads`) | Yes: `brew cleanup --prune=30` at most once a week, and the downloads | Mole when on; else the Homebrew step (`brew cleanup --prune=all`) |
| Docker build cache | Partly: `docker builder prune --filter until=168h`, only for the current docker context and only while its engine runs | Mole when on and the context is Docker Desktop; else the Docker Desktop step (`docker builder prune -af`) |
| Docker images, containers, networks | Only dangling images (`docker image prune -f`) | Docker Desktop step (`docker system prune -af`) |
| OrbStack data | Partly (build cache and dangling images when OrbStack is the context and runs) | OrbStack step, unchanged |
| Trash | Yes: empties all of it | The Trash step (old items only) while "Leave the Trash alone" is on; Mole when it is off |

The rule: when Mole is installed **and** on, a pile of an app step that Mole also removes is left to
Mole (`CleanerPile.mole`, `CleanerRegistry.pilesLeftToMole`): the script gets `--skip <pile>`, the
preview says "Mole handles this", and a step whose every pile goes to Mole does not run at all
(outcome skipped "Mole handles this", estimate 0, not a reason to ask when its tool is busy). With
Mole off or missing, the app's steps do everything. The 0.3 cleaners (pnpm, OrbStack) keep their
behaviour: their piles are wider than Mole's narrower commands. `RegistryTests.testNoPileHasTwoOwnersInAnyRun`
checks every combination of cleaners, Mole on or off, both Trash settings and the Xcode hand-over: no
path or command is claimed by two steps of one run (`CustomCleanerEngineTests` repeats it with custom
cleaners installed). Mole keeps running last.

**The Xcode hand-over (0.5).** Mole (1.78, `xcode_build_tooling_process_state` in its
`lib/core/app_protection.sh`) leaves derived data, build products and device support alone while a
process named exactly `Xcode`, `xcodebuild`, `xctest`, `XCTRunner`, `XCBBuildService` or
`swift-frontend` runs: Xcode.app being open is enough, so for someone who keeps Xcode open those piles
were never cleaned. Mole prints "Skipped in this preview · Xcode" only in a dry run, so the app checks
the same condition up front instead of parsing output: `CleanerPile.moleSkipsWhileRunning` lists the
names, the activity probe reports `ActivityReport.processNames`, and when a clean or preview starts
(`Coordinator.runSettings`) the piles whose gate trips go into the run's `Settings.moleSkippedPiles`
(never stored). `CleanerPile.handledByMole` then gives them to the Xcode step (no `--skip` for them;
its log says why) and Mole's run adds their paths to its temporary whitelist with the Trash entry
(`CleanerRegistry.pathsHandedFromMole`), so even if Xcode is closed by the time Mole runs, Mole keeps
them. Simulator caches and unavailable simulators stay with Mole (both steps skip simulator caches
while a simulator runs).

### The new cleaners (0.4)

All run as you, never through the root helper, with the tool's own commands where there is one.

- **Xcode** (`clean_xcode.sh`): `derived-data` (`~/Library/Developer/Xcode/DerivedData/*`),
  `unavailable-simulators` (`xcrun simctl delete unavailable`; when `xcode-select` points at the
  Command Line Tools the script uses Xcode's own `simctl`), `device-support` (per
  `<platform> DeviceSupport` folder the two newest OS versions are kept, and any folder changed in the
  last 90 days; the rest goes), `simulator-caches` (`~/Library/Developer/CoreSimulator/Caches/*`, kept
  while Simulator or any simulator runs). Archives, Products, available simulators and UserData are
  never touched (the script refuses paths outside `~/Library/Developer` and anything under Archives).
  Preview: sizes of each pile and the unavailable simulators (`xcrun simctl list devices unavailable`).
  Busy while `xcodebuild`, `swift-build`, `swift-frontend`, `swiftc`, `clang`, `ld`, `actool`,
  `ibtool` or `xctest` runs.
- **Homebrew** (`clean_brew.sh`): `brew cleanup --prune=all` (old versions, stale locks, every cached
  download; nothing is uninstalled, no autoremove, no update). Preview: `brew cleanup --prune=all
  --dry-run`, figure from Homebrew's own "would free approximately" (1024-based). Busy while a `brew`
  command runs.
- **Docker Desktop** (`clean_docker.sh`): only when the Docker Desktop app is installed and its engine
  already answers at `~/.docker/run/docker.sock` (never started); every command goes to that socket
  with Docker Desktop's own `docker`, so OrbStack is never touched. `docker system prune -af` and
  `docker builder prune -af`; volumes never. With the build cache left to Mole it runs `container
  prune`, `image prune -a` and `network prune` instead (system prune would take the cache), and if
  the current docker context is not Docker Desktop (Mole would not reach it) it prunes the cache
  itself. Preview: `docker system df` (volumes not counted). Busy while Docker Desktop runs containers
  (the probe asks its socket, only while `com.docker.backend` runs) or a docker command is in flight.
- **Trash** (built in, `TrashSweeper` in CleanRunner `TrashCleaner.swift`): off by default
  (Settings › Cleaners; age 7–365 days, default 30). Only items directly in `~/.Trash`. When an item
  went to the Trash is the later of its `NSURLAddedToDirectoryDateKey` (APFS records it when an item
  is moved into a folder) and its `ctime` (the move sets it too); an item with neither date is kept,
  each is checked again just before removal, and links are removed as links. Limits: Trash folders on
  other volumes are not looked at; on a file system without added dates only `ctime` counts; touching
  an item in the Trash (renaming, tagging) starts its count again. Listing the Trash needs Full Disk
  Access for the app; without it the preview and the step fail with that reason. It never touches
  Mole's whitelist: "Leave the Trash alone" keeps working as before.

### Your own cleaners (0.5)

`Settings.customCleaners` (`CustomCleaner` in CleanCore `CustomCleaners.swift`), at most 20, ids
`custom-<8 hex>`; on/off is in `enabledCleaners` like any cleaner, minimums in `minimumBytes`. A
cleaner that cannot be decoded (a later version's kind) is dropped alone; the others load. Deleting
one removes its switch and minimum; History keeps its name (`CleanerResult.name`). Settings › Your
Cleaners (`CustomCleanersPane.swift`): a list that scrolls inside its box beyond five rows, Add /
Edit (sheet) / Duplicate / Script… / Export… / Delete (confirmed), Import….

**Empty a folder** (`CustomFolderSweeper` in CleanRunner `CustomCleanerRunner.swift`, in the app as
the user, no shell): removes the items directly in the folder, optionally only those whose newest
modification date (the item and everything inside it, links not followed; more than 200,000 entries:
kept) is older than N days, and/or whose name matches an `fnmatch` pattern (case-insensitive). The
folder stays. Rules (`CustomFolderRules` in CleanCore `CustomFolderRules.swift`), each with a message
the editor and the log show:

| Rule | Refused |
|---|---|
| `awkwardSpelling`, `unresolvable` | a path with leading or trailing spaces or a line break (never trimmed: `cache ` is not `cache`); a path realpath cannot resolve (more than 32 links in total, too long, a dangling link): libc gives up before the kernel does, so such a path is refused rather than checked as if its links were folders |
| `outsideHome`, `homeItself` | anything not inside the home folder (`/`, `/Volumes/…`, other users), and the home folder itself |
| `tooShallow` | a folder directly in the home folder (`~/.gradle`, `~/Projects`): at least two levels down |
| `personal` | Desktop, Documents, Downloads, Pictures, Movies, Music, Public, Applications, and everything in them |
| `cloud` (home) | Dropbox, Google Drive, OneDrive (also "OneDrive - …"), Box, Creative Cloud Files directly in the home folder |
| `library` | `~/Library` and every folder in it except below Caches, Logs and Developer (`~/Library/Caches/<x>…`), and below Application Support only where a folder below the app's is named as a cache (starts with "cache" or ends with "cache"/"caches": `Cache`, `CachedData`, `Code Cache`, `GPUCache`) |
| `cloud` | `~/Library/Mobile Documents` (iCloud Drive), `~/Library/CloudStorage` |
| `secrets` | `.ssh`, `.gnupg`, `.aws`, `.azure`, `.kube`, `.docker`, `.password-store`, `~/Library/Keychains`, `~/.config/gh`, `~/.config/gcloud`, `~/.config/op`, `~/.local/share/keyrings`, `~/.cargo/credentials.toml` |
| `trash` | `~/.Trash` (the Trash cleaner owns it) |
| `neverRemoved` | Xcode Archives and UserData (and any folder containing them) |
| `gitInternals`, `gitRoot`, `holdsRepositories` | anything inside `.git`, `.hg`, `.svn` or `.jj`; a repository (one of those inside, or a bare git repository: `*.git`, or `HEAD` + `objects` + `refs`) or a folder inside one, unless "This is a build folder" is ticked (`isBuildFolder`; the version-control folder itself is still never an item); a repository one or two levels down (more than 20,000 folders to look at: refused) |
| `mountPoint`, `notAFolder` | a mount point; a file |
| `ownedByBuiltIn`, `ownedByMole`, `ownedByCustom` | a folder inside or containing a built-in pile's path claim, a pile only Mole removes (`~/.npm`, pip, uv, Yarn, Bun, Homebrew's cache), or another custom cleaner's folder: "Already handled by …" |

Paths are expanded (`~`), cleaned (`.`, `..`, `//`, trailing `/`) and compared without regard to case
or Unicode normalisation. Both the path as written and its real path (symlinks resolved, also through
a not-yet-existing tail) must pass. Where it is enforced: the editor and the import review (save time,
`CustomCleanerEditor`, `RecipeImportSheet`), and `CustomFolderSweeper.resolve()` before every preview,
estimate and run (`scan`) and again right before removing (`remove`, which also refuses if the real
path changed since the listing). Listing and removing work from the folder opened with
`O_DIRECTORY | O_NOFOLLOW` whose kernel path (`F_GETPATH`) is the checked real path, with the device and
inode of the listing: per item `fstatat` (same device and inode, not a mount point, still matching the
pattern and age) and then `unlinkat`, a folder emptied the same way through `openat(O_NOFOLLOW)`, so a
link swapped into the path after the check is never followed and other volumes are never entered. Tests: `CustomFolderRulesTests` (fixtures with links into
Documents, out of the home folder, to `/` and back to home; case and NFC/NFD spellings; 3,000 fuzzed
paths; and the review's cases: a 20+20 link chain only the kernel resolves, a dangling link, trailing
spaces, repositories two levels down, bare and Mercurial repositories, `precached-…`, sync folders),
`CustomFolderSweeperTests` (links never followed, items or the folder swapped after the listing).

**Run a command**: `/bin/zsh -f -c <command>` (no startup files) as the user, from the home folder,
with the cleaners' environment (PATH, HOME, USER, LOGNAME, LANG, TMPDIR), the user's time limit
(1–120 min), output streamed to the log; freed space is the free-space difference like any step.
`CustomCleaner.ranByHand` is set when a run started by hand (`trigger == .manual`) succeeds and
cleared when the command changes; until then `Coordinator.automaticCandidates` leaves it out of
automatic cleaning (its log: "not run by hand yet"). It is never estimated; its preview shows the
command and "cannot be previewed", or runs the user's own preview command (parsed for a
`Would free:` line). Busy rule: a process whose executable name is one of `busyProcessNames`
(case-insensitive).

**Recipes** (`CustomCleanerRecipe`): `{"format":"cleanmymini-recipe","version":1,"cleaners":[…]}` with
name, kind, folder/age/pattern/build-folder or command/preview command/time limit, busy names and a
minimum in MB; never ids or `ranByHand`. Import shows every entry in full, refuses folders that break
a rule (and anything past 20), adds folders switched on and commands switched off.

### Options for the built-ins (0.5)

Settings › Cleaner Options: Xcode `xcodeKeepDerivedDays` (`clean_xcode.sh --keep-derived-days N`:
a project folder with anything changed in the last N days, three levels deep, keeps its derived data),
Homebrew `brewPruneDays` (`clean_brew.sh --prune-days N` → `brew cleanup --prune=N`), pnpm
`pnpmKeepStore` (`clean_pnpm.sh` without `--all`: `pnpm store prune` and the caches). Minimums
(`Settings.minimumBytes`, decimal): in a clean of more than one cleaner, a cleaner whose current
estimate is under its minimum is skipped with the reason "would free less than 200 MB" (row: "under
200 MB"); an unknown estimate runs, a step Mole takes entirely keeps its own reason, a single run
always runs. Mole: `mo clean --help` (1.78) offers `--dry-run`, `--external PATH` (cleans another
volume's metadata), `--whitelist` (interactive) and `--debug`; none is a safe, useful addition, so
there are no extra arguments. Instead `moleKeepPaths` (Settings › Mole › Paths Mole keeps, `~/` or
absolute, at most 50) are added to the whitelist for each Mole run next to the Trash entry, one
`# Added by CleanMyMini for its Mole run: keep this path.` comment per path, and removed right after
(also after a crash, by `removeLeftovers`). A run refuses to start unless the Trash entry (when that
setting is on) and every keep path are verified in the file.

### Schedule, totals and trend (0.6)

**Schedule** (`Settings.schedule`, `CleaningSchedule` and `ScheduleCalendar` in CleanCore
`Schedule.swift`): off, weekly (`weekday` 1 Sunday … 7 Saturday) or monthly (`dayOfMonth` 1–28), at
`hour:minute` local time. No launchd job: the coordinator's existing tick (every 60 s, 15 s when space
is low) checks it after the low-space trigger. `Settings.scheduleLastSlot` is the latest slot already
dealt with; it is set to now whenever the schedule is switched on or changed (slots before that are not
owed), to the slot when a scheduled clean starts (saved at once, so a quit does not repeat it), and
brought back to now if it lies in the future (the clock was set back). `ScheduleCalendar.dueSlot`
returns only the latest slot at or before now, so any number of missed slots (asleep, off, app not
running) give one clean. Slots are found per day with `Calendar.nextDate(matching:…, .nextTime,
.first)`: a time skipped by daylight saving runs at the next time that exists (02:30 → 03:00), a
repeated time runs at its first occurrence. A due slot then goes through the automatic path with
trigger `.scheduled` (`RunTrigger.isUnattended` covers both): it waits while another clean's cooldown
runs (start of the latest history record + its steps' seconds + `cooldownHours`; any trigger, also a
clean by hand) and while the first preview has not been seen (no notification: the panel says so);
it runs `automaticCandidates` (a command not yet run by hand is left out), minimums apply; a busy
cleaner makes it ask (`question(…, scheduled: true)`, "Scheduled clean — something is in use") and
wait; if the tool becomes idle while the question is open it cleans everything, as the low-space
clean does; "Not now" snoozes and the slot stays owed, so it asks again after the snooze; "Skip busy"
with everything busy marks the slot done. A scheduled clean is followed by the cooldown phase.
`AppState.scheduleNext` (`ScheduleCalendar.nextRun`) is what the panel's footer ("Next Sun 03:00") and
Settings ("Next: Sunday 03:00.") show: now while a slot is owed, the end of the cooldown while it
waits for it, else the next slot. Dry runs print `schedule: …` lines for each decision.

**Totals** (`CleaningTotals` in CleanCore `Totals.swift`, `FileTotalsStore`): `totals.json` next to
`history.jsonl` (which keeps the newest 500 cleans). On launch the coordinator loads it and adds any
history record newer than its `through` date (a clean recorded just before a quit); with no file
(an install from before 0.6, or a damaged file) it is built from the whole history once. Each clean is
added as it is recorded. The figure per clean is `RunRecord.freedBytes`, the one History has always
shown (free space after minus before, or the steps' own gains when that is not positive); per cleaner,
the free-space gain around each successful step. "Since" is the first clean counted, so after
trimming before 0.6 it reads "since <first recorded clean>".

**Trend** (`FreeSpaceSample`, `TrendRules`, `FileTrendStore`): `trend.json` next to the history, a
reading at most once an hour from the tick and one marked `c` right after each clean, written
atomically. Readings older than 90 days are dropped, those older than 14 days thinned to one per
6 hours (the lowest; a clean in the slice keeps its mark): at most about 650 readings. A reading dated
after the newest one (the clock went back) replaces the later ones. A file that cannot be decoded is
treated as empty. The panel's `TrendBox` (CleanUI `TrendChart.swift`, drawn with paths, no Charts) shows
the last 56 days as at most 112 points (lowest per slice) with a green dot per clean, the total freed
next to its title, and a VoiceOver summary ("Free space over 8 weeks: lowest 3.8 GB, now 38.2 GB, 9
cleans."). It appears once there are two readings, only while monitoring; it adds 73 pt to the panel
(404 → 477 pt with nine cleaners, `RhythmUITests.testTrendFitsThePanelsHeightBudget`), which leaves it
well inside a 1280×720 display, so it is always shown rather than folded away.

### Command line and Shortcuts (0.7)

One control channel into the running app; the `cleanmymini` command and the Shortcuts actions are
thin clients, so the cleaning rules stay in the coordinator.

**Channel** (`Sources/CleanControl`, no app code): a Unix domain socket,
`~/Library/Application Support/CleanMyMini/control/control.sock` (the per-user temporary folder's
`CleanMyMini-control/` if that path is too long for a socket). The folder is created 0700 (an existing
one must belong to the user and is made 0700; a symlink is refused), the socket is 0600, and every
connection's peer is checked with `getpeereid` (same user only). A socket file left by a copy that
quit is replaced; a live one (another copy answers) or a file that is not a socket makes the second
copy run without a channel (`control: not started: …` in its log). Protocol (`ControlProtocol.swift`,
version 1): the app sends a `hello` line (version, build, dry run, pid), the client one request line
`{"v":1,"cmd":"clean","cleaners":["xcode"],"busy":"skip|wait|force","waitSeconds":60,"forceOrbStackReset":false}`,
the app progress events (`waiting`, `step`, `line`, `stepDone`), then `result` and/or `error`, and
`end` with the exit code. One request per connection, at most 16 KiB, which must arrive within 10 s
in all; cleaners are registry ids (`[A-Za-z0-9_-]{1,64}`, at most 64), never paths or commands;
unknown fields are ignored. At most 8 clients at once (more get `busy`). Writes to a client go
through its own queue with `SO_NOSIGPIPE` (a connection whose option cannot be set, because its peer
already left, is dropped) and a 5 s write timeout; a client that leaves or reads too slowly (more than
1 MiB queued) is dropped and the run goes on. Requests are answered by `ControlService`
(CleanEngine) through `Coordinator.remoteClean`, `remotePreview` and `remoteStop`
(`Coordinator+Remote.swift`).

**Rules of a remote clean** (trigger `commandLine` or `shortcut`; `RunTrigger.isRemote`; neither is
`isUnattended` nor `isByHand`): refused while the app cleans, asks, previews or another remote clean
waits (exit 3); refused before the first preview seen in the app (`cleaningReviewed`; a remote preview
sets `PreviewRun.remote`, opens no window and does not count) (exit 4); no ids: `enabledCandidates`,
ids: each must be known (2), available (1) and switched on (4); a custom command not yet run by hand
is left out and a remote run never sets `ranByHand`; OrbStack in Confirm first mode is left out unless
`forceOrbStackReset`. Busy cleaners are never asked about: `.skip` leaves them out (`held`, "in use
(reason)"), `.wait(seconds)` probes again every 5 s (`clock.sleep`) without holding the app, then
skips what is still busy, `.force` runs them, except a busy OrbStack in a full-reset mode without
`forceOrbStackReset`. What runs is decided again after the last await (availability, settings, a
second probe after a wait), so a cleaner switched off or a command edited while it waited does not
run. Everything busy: nothing runs, no history (3). Minimums, the target and Stop apply as usual; a
cooldown or snooze in progress is kept after the run. `stop` stops a running clean after its step,
ends a remote wait, and leaves a question to the user. Failed steps make exit 1.

**Command** (`Sources/CleanMyMiniCLI`, `CleanControl/CLI.swift`): built as `CleanMyMiniCLI` and
copied to `Contents/Helpers/cleanmymini` (not `Contents/MacOS`: the name would clash with
`CleanMyMini` on a case-insensitive disk), signed with identifier `com.hetge.CleanMyMini.cli` and the
hardened runtime. Socket: `--socket PATH` or `CLEANMYMINI_SOCKET`, `--dry-run` for a dry run's own
socket, else the real one. `status`/`free`/`list`/`last` without a running app read the settings,
history and disk themselves (`status` runs the bundle's `CleanMyMini --print-status`); `clean` and
`preview` open the app with `open -g` and wait up to 30 s for its socket, only for the real socket and
only from inside a bundle (`--no-launch` to fail instead); `stop` never opens it. `clean` and `stop`
print `Talking to CleanMyMini <version> (build, dry run, pid)` on stderr first. Settings › General ›
Command line tool (`CommandLineTool` in CleanUI) links `cleanmymini` into the first writable of
`/usr/local/bin` and `~/.local/bin` (created if missing), replaces only a link to some
`…/Contents/Helpers/cleanmymini`, never anything else, and guesses whether the folder is on PATH from
`/etc/paths`, `/etc/paths.d` and the user's shell startup files.

Since 1.0, with `--json` a failure of the command itself (no result from the app) is also printed on
standard output, as the result's shape without `result`:
`{"ok":false,"exitCode":1,"error":{"code":"notRunning","message":"…"}}` (`CLIFormat.jsonError`); the
message also goes to stderr as before, and exit codes are unchanged. The command's own codes are
`usage` (exit 2; `--json` anywhere on the line counts, even when the rest does not parse),
`notRunning`, `launchFailed`, `timedOut` and `connection` (exit 1); errors from the app keep the app's
codes (`busy`, `notReviewed`, …) inside the usual object with `result`. The read-only commands
(`status`, `free`, `list`, `last`) wait at most `CLI.answerTimeout` (30 s) for each event of a
running app (`CLIInvocation.answerTimeout`, `ControlClient.run(_:eventTimeout:)`), then fail with
`timedOut`; `preview`, `clean` and `stop` follow a run and keep waiting (the hello still has its 5 s).

**Shortcuts** (`Sources/CleanMyMini/Intents.swift`): App Intents `CleanNowIntent`,
`PreviewCleanIntent`, `GetFreeSpaceIntent`, `GetLastCleanIntent`, a `CleanerEntity` query (cleaners
that are on and here), a `CleanReport` transient entity (summary, bytes, date) and four App
Shortcuts. They call `ControlService.shortcutClean/…` (`ShortcutActions.swift`, tested in
`RemoteControlTests`) with trigger `shortcut`; "wait" waits up to 10 minutes. Xcode would make the
metadata Shortcuts reads; SwiftPM does not, so `tools/build-app.sh` does what Xcode does: it compiles
with `-emit-const-values` and the toolchain's App Intents protocol list
(`usr/share/swift/SwiftConstantValues/AppIntents.json`), then runs `xcrun appintentsmetadataprocessor`
on the app module's sources, the `.swiftconstvalues` files and the binary, writing
`Contents/Resources/Metadata.appintents` (`extract.actionsdata`, `version.json`) before signing, and
fails if any of the four actions is missing. The system indexes it (`linkd`) for an app in
/Applications; a copy elsewhere, or one never launched from there, may not show up in Shortcuts.

### Updates (0.8)

No Sparkle and no feed of our own: the source is GitHub's releases API of this repository,
unauthenticated. The work is in `Sources/CleanUpdate` (Foundation and Security only, tested in
`CleanUpdateTests`); the app's `Updater` (`Sources/CleanMyMini/Updater.swift`) schedules it and writes
`AppState.update` / `AppState.whatsNew`; the panel line, Settings › Updates and the "What's new"
window are in CleanUI `UpdatesPane.swift`.

**Check** (`UpdateChecker`): `GET https://api.github.com/repos/hetGE/cleanmymini/releases/latest`
(with the hidden default `updatesIncludePrereleases` set: `releases?per_page=20`, highest version)
through an ephemeral session without cookies, cache or credentials; headers `User-Agent:
CleanMyMini/<version>`, `Accept: application/vnd.github+json`, `X-GitHub-Api-Version`, `Accept-Language:
en`, and `If-None-Match` with the stored ETag (a `304` reuses the stored body). `404` (the answer while
the repository is private) is "no information": quiet, no banner, no back-off; Settings says "Could not
check. No release information is published yet." only after Check Now. `403`/`429` with
`X-RateLimit-Remaining: 0`/`X-RateLimit-Reset` or `Retry-After` wait until then. Other failures back
off 1, 2, 4… hours, at most 24 (`CheckSchedule`). Checks: 10 s after launch unless one ran in the last
hour, then whenever due (a 15-minute timer), only while Settings › Updates › Check for updates
automatically (`Settings.checkForUpdates`, default on) is on; Check Now any time. Versions compare by
semantic versioning (`SemanticVersion`: pre-releases sort before their release; drafts and
pre-releases are ignored).

**Offer** (`ReleaseFeed.verdict`): the release must have the assets `CleanMyMini-<version>.zip` and
`CleanMyMini-<version>.zip.sha256`, both `https://github.com/hetGE/cleanmymini/releases/download/…`
(no credentials, no `..`), the zip at most 64 MB and the checksum file at most 1 KB; otherwise it is
offered with its release page only. Settings shows the first three notes (the body up to `## Install`)
with Update, Release Page, Show… (the update window), Later and Skip This Version. One notification per
version (`notifiedVersion`), none for a skipped one, posted only while no clean, question or preview is
open; clicking it opens the update window (`UserNotifier.clickTarget`; other notifications open the
panel). See "The update window" (1.1.1) for the window, the panel line and the menu bar marker.

**Install** (`UpdatePipeline`, `ZipArchive`, `CodeVerifier`, `BundleSwap`, `Relauncher`), refused
(release page instead) while cleaning, asking or previewing, and for a copy that `InstallPlace.refusal`
rejects: not an `.app`, translocated, on a read-only volume, its folder or itself not writable, not in
`/Applications` or `~/Applications`, or not a release build (the running copy must satisfy the same
Developer ID requirement as an update). Then:

1. A staging folder on the app's volume (`FileManager.url(for: .itemReplacementDirectory, …)`).
2. Download the `.sha256` and the zip: the first URL must be the repository's release download, redirects
   only to https `github.com` or `*.githubusercontent.com`; the body must be exactly the announced size
   (stopped as soon as it is larger).
3. The checksum file must be one line `<64 lowercase hex>  CleanMyMini-<version>.zip` (`ChecksumFile`;
   what `shasum -a 256` writes; tested against the real files in `build/release/`), and match.
4. The zip's central directory is read before unpacking: every entry inside `CleanMyMini.app/`, no
   absolute paths, `..`, `.`, empty parts, backslashes, control characters, symbolic links, encryption,
   zip64, duplicate names (ignoring case), at most 20,000 entries and 512 MB; `Contents/Info.plist`
   present. `ditto -x -k --noqtn` unpacks it, and the tree is checked again with `lstat` (only the app
   at the top, regular files and folders only, no hard links).
5. `CodeVerifier.release.verifyUpdate`: `CFBundleIdentifier` exactly `com.hetge.CleanMyMini`, version
   equal to the offered one and greater than the running one; `SecStaticCodeCheckValidity` with
   `kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate` and the requirement
   `anchor apple generic and identifier "com.hetge.CleanMyMini" and certificate leaf[subject.OU] =
   "7T4C477WWF" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate
   leaf[field.1.2.840.113635.100.6.1.13] exists`; the same for `Contents/MacOS/CleanMyMiniDaemon`
   (identifier `com.hetge.CleanMyMini.daemon`) and `Contents/Helpers/cleanmymini`
   (`com.hetge.CleanMyMini.cli`); the requirement `notarized`; and `spctl --assess --type execute`
   must say `source=Notarized Developer ID` with this team. No flag relaxes any of this.
6. If a clean started meanwhile, wait for it to end. `renamex_np(…, RENAME_SWAP)` exchanges the new
   and the installed bundle in one step (rename aside and back where the file system cannot swap); the
   signature is checked again in place and the swap undone if it fails; the old copy and the staging
   folder are deleted.
7. `/bin/sh` in a session of its own waits (at most 30 s) for this pid to exit, then runs `open <app>`
   (a dry run: the bundle's executable with the same test flags, minus `--update-current-version`,
   `--update-auto-install`, `--update-step-delay`); the app quits. From 1.1.2 the shell then checks
   2 s later (`ps`) that a process of the new copy's executable runs, and runs the command again if
   not, 3 tries in all (`open` can find the old copy still registered and do nothing). What's New
   after an update is brought in front of other apps' windows like any window the user asked for.

Any failure deletes the staging folder and says so in the panel and Settings: "The update could not be
verified, so it was not installed. …" (refused by a check) or "The update did not finish. …" (network),
with Release Page. A dry run installs only from a test feed (`--update-feed`) into a copy outside
`/Applications` and `~/Applications` (with `--update-allow-any-location`); anything else is refused.

**After an update**: `CleanMyMini.lastLaunchedVersion` (defaults) older than the running version, or
missing on an install with history or a finished welcome, is a first launch of a new version.
"What's new" (the running version's entry of `Contents/Resources/CHANGELOG.md`, which build-app.sh
copies in; also Settings › Updates › What's new) opens by itself only when the stored version is
1.0.0 or later and lower than the running one (`WhatsNewRules.opensAtLaunch`), never at a launch
that opens the welcome: updating from 0.x, or with no stored version, shows the welcome instead (1.0
build 11). On every first launch of a new version `PermissionCenter.recheckAfterUpdate()` checks the root helper: one that is
older, or registered but not answering, is re-registered once (the daemon exits by itself when its
binary changes, and launchd starts the new one at the same path); one waiting for approval shows in
Permissions as before.

### The update window (1.1.1)

1.0 offered an update only through one notification, a small line in the panel and Settings ›
Updates, which was easy to miss. Now, while an offer *stands* (`UpdateStatus.offerStands`: not
skipped, no Later in force):

- **Window** (`AppWindows.Kind.update`, `UpdateWindowView` in `UpdatesPane.swift`): app icon, "CleanMyMini
  1.2 is available", "You have 1.1.", the notes in the same ticked, scrolling list as What's new
  (`ReleaseNoteList`), a small "Release page" link and Skip This Version, Later (also Esc, as in other
  apps' update dialogs) and Update
  (default). Update, Later and Skip are the same `UpdateActions` as Settings › Updates (Later and Skip
  also close the window). While installing it shows the same progress and failure texts as Settings
  (`UpdateInstallStatus`), with Hide; when this copy cannot replace itself (outside Applications, a
  development build) or the download was refused by the checks (`UpdateStatus.releasePageOnly`), the
  default button is Release Page instead of Update.
- **By itself** (`UpdateWindowRules.decide`, pure, `UpdateWindowTests`): when an offer is first found
  and 2.5 s into every launch while one is stored; at most once per launch for a version (opening it by
  hand counts); never for a skipped or put-off offer or during an update. It *waits* (asked again every
  2 s) while a clean, question or preview runs, while the welcome is open or still to open at this launch,
  while What's new is open or about to open, and while the panel is open. Opened by itself it uses
  cooperative activation (`NSApp.activate()`, then `orderFrontRegardless`): macOS decides whether the app
  becomes active, so typing in another app keeps the keyboard, and the window is on top either way;
  while another of the app's windows is key (Settings, say) it only comes to the front, not key.
  Opened by hand it activates as the other windows do. It brings the Dock icon in "Menu bar only" like the
  welcome, Settings and the log (`DockDecision.windowKinds`).
- **Close button** (title bar, or ⌘W): "not now" for this launch only
  (`UpdateWindowRules.closeButton`): nothing is stored, the window does not come back by itself until
  the next launch, and the marker and the panel line stay.
- **Menu bar marker** (`UpdateStatus.showsMenuBarMarker`, drawn by `MiniIconRenderer.paintUpdateMarker`):
  a 5 pt dot at the icon's top right corner, cut out of the drawing under it by a clear ring, in the ink
  colour, so template icons stay template (light and dark menu bars) and colour states use the label
  colour. It is drawn on every frame of every Mac and state, apart from the animator's inputs.
  VoiceOver: "… free. Update available". Skip, Later and an installed update take it away; a Later that
  has run out is cleared on the updater's next 15-minute tick, and the marker returns.
- **Panel line**: first in the panel (it used to come after the permission, error and first-preview
  notes, in caption size): a tinted, outlined box with the title in semibold, "You have 1.1." and
  Details… (the window), Later and Update (Release Page where one click is not possible).

### Preview and the first clean

Preview (the panel's Preview button, the eye on each row, Settings › Automatic Cleaning) lists what a
clean would remove, deleting nothing, and streams into the Cleaning log in preview mode (banner
"Preview — nothing is deleted", a "would free" figure per cleaner, a total, and a "Clean all now" /
"Clean <cleaner> now" button that starts the real run through the normal path, busy check included).
It is not the app-wide `--dry-run` test mode: in code it is `preview` / `PreviewRun` /
`PreviewResult` (CleanCore `Preview.swift`, `ScriptRunner.preview` in CleanRunner `Preview.swift`).
A preview is kept in memory only: never in the history, never replacing a cleaner's last log.

| Cleaner | Preview path (read-only) | Figure |
|---|---|---|
| Power log | root helper `cleanPowerlog(dryRun: true)` (size only; skipped when the helper is off) | about |
| Apple AI data | `clean-appleai.sh --dry-run --user-only`, plus the root helper's `cleanAppleAIAssets(dryRun: true)` for the bundles | about |
| pnpm store | `clean_pnpm.sh --all --dry-run` (`pnpm store path`, `pnpm cache path`, `du`) | about |
| OrbStack | `clean_orb.sh [--prune] --dry-run`: OrbStack's files with sizes; while it runs, `docker system df` and `orbctl list` | about; "up to" in prune mode while OrbStack is stopped |
| Mole | `mo clean --dry-run`, with the same Trash protection as a run | at least |
| Xcode | `clean_xcode.sh [--skip …] --dry-run` (du, stat, `xcrun simctl list devices unavailable`) | about |
| Homebrew | `clean_brew.sh --dry-run` (`brew cleanup --prune=all --dry-run`) | about |
| Docker Desktop | `clean_docker.sh [--skip build-cache] --dry-run` (`docker system df` at Docker Desktop's socket, only while it runs) | about |
| Trash | the Trash step's listing (oldest first, with dates and sizes) | about |
| System leftovers | `UserTempSweep.scan` (read-only) per user place, plus the root helper's `cleanSystemLeftovers(dryRun: true)` per system folder | about |
| Your folder cleaners | the sweeper's listing (largest first), after the rules | about |
| Your commands | the command, "cannot be previewed"; or the user's preview command | unknown (or that command's `Would free:`) |

The scripts' `--dry-run` never starts, stops or quits anything and runs while a tool is busy (the busy
reason is noted in the log). Each ends with one line `Would free: about|at least|up to <size> (<n> KB)`,
which the app parses. 1.1 added the root helper's `cleanSystemLeftovers` verb (protocol version 4);
its paths are compiled into the helper, like the others.

First clean: `Settings.cleaningReviewed` is false on a new install. Until a preview has finished (with
at least one cleaner) or the user clicks Allow now (Settings › Automatic Cleaning), "Clean all now",
a row's run button and the Dock menu's Clean Now show the preview instead, and an automatic clean does
not start: a `previewFirst` notification is posted once per launch and the panel says why. An
install from 0.1 that has history is marked reviewed at launch (it already knows what a clean does), so
its automatic cleaning goes on unchanged.

OrbStack mode: new installs default to prune (`Settings().orbMode`). A stored settings blob without
`orbMode` decodes as the full reset (0.1's default), and a 0.1 install with history that never saved
settings is given the full reset explicitly once, so existing users keep what they had.

Show script (Settings › Cleaners › Script…, and the Cleaning log's header): a read-only sheet with the
step's command line and the embedded script (`ScriptRunner.script`), or for Mole its fixed command
line and how the Trash is protected. Copy puts the text on the clipboard; nothing can be edited.

### Welcome and detection

Detection (`ToolDetector` in CleanRunner; the model `Detected` / `DevTool` in CleanCore `Detection.swift`)
looks for Xcode, Homebrew, pnpm, npm, Bun, Yarn, OrbStack, Docker Desktop and Mole. It is read-only and
launches nothing: app bundles at their usual paths or wherever LaunchServices knows their bundle id
(`com.apple.dt.Xcode`, `dev.kdrag0n.MacVirt`, `com.docker.docker`), executables in the usual Homebrew and
user folders (nvm and Volta for npm and Yarn), and data folders that exist (DerivedData, `~/.npm`,
`~/Library/pnpm/store`, …). A tool is installed when its app or an executable exists; data folders alone
are "leftovers". pnpm is looked for only on the cleaners' own PATH (`ToolDetector.cleanerPath` =
`ScriptRunner.searchPath`, checked by a test), so "installed" means the pnpm step can find it. Docker
Desktop is the app only (OrbStack ships a `docker` command too). Every lookup goes through `FileLookup`,
so the tests run on fixtures. The recipe per tool (`ToolDetector.recipe`) is where 0.4's cleaners add theirs.

The coordinator runs detection with every availability check (launch, popover, preview) and publishes
`AppState.detected`; a cleaner whose tool (`CleanerID.requiredTool`) is not installed is unavailable with
the reason "<tool> is not installed": hidden in the panel, never run or estimated, and shown as
"Not installed" in Settings › Cleaners (no switch) and under its own pane.

The welcome (`Sources/CleanUI/Welcome.swift`, window `AppWindows.Kind.welcome`, 620×500) opens by itself
once, on a fresh install: no `welcomeDone` flag, no history and `cleaningReviewed` false
(`WelcomeRules.showsAtLaunch`). Installs from 0.1 or 0.2 that have cleaned or previewed never see it.
Four steps, each skippable (Skip, or the close button): welcome (the chosen Mac's app icon); Found on this
Mac (chips for what is installed, a switch per cleaner or "Not installed"; switches write
`enabledCleaners` at once); Permissions (the Settings rows, re-checked every 2 s; Enable registers the root
helper right there; Later goes on); preview (starts a Preview of every enabled cleaner, shows the figures
and the "could free" total next to the Mac's face; finishing it sets `cleaningReviewed`; while the welcome
is open the preview does not open the Cleaning log, Show details does). Closing it in any way sets
`welcomeDone`. It is reopened from Settings › General › Welcome (Show Welcome…). The window is brought to
the front and made key in all three Show app in modes. Step changes fade only when Reduce Motion is off.

### Hardening (0.9)

0.9 added no features. What changed underneath, for whoever touches these parts next:

- **Sizes** are decimal everywhere (`ByteSize` in CleanCore: 1 GB = 10⁹ bytes, as Finder, About This
  Mac and Storage settings count). `Format.bytes`, `LogLines.bytes`, `StatusReport`, the Shortcuts
  dialog, `CLIFormat.bytes` (CleanControl cannot import CleanCore; it repeats the rule and
  `CLITests.testFormatting` pins it), the daemon's messages and the scripts' `human()` all follow it.
  `DiskReading.freeGB` and the thresholds are decimal too, so "5 GB" in Settings is what the panel
  shows. Free space is still `statfs` `f_bavail` (what `df` and `diskutil` call free), not Finder's
  figure, which adds purgeable space. Machine fields stay as they were (`Would free: … (<n> KB)` is KiB).
- **Deleting.** The Trash step refuses a `~/.Trash` that is not a real folder and removes items
  relative to the folder opened with `O_NOFOLLOW` (`CustomFolderSweeper.removeEntry`). `clean_orb.sh`
  sends every docker command to `~/.orbstack/run/docker.sock`. Mole keep paths with `..`, `//` or
  control characters are refused, and `MoleTrashGuard.moleAccepts` mirrors Mole 1.78's whitelist
  loader, so a run never counts on an entry Mole drops. The daemon stops only processes whose open
  deleted file is exactly the power log database (`PathRules.powerlogHolders`, `lsof -F pn`). The
  Apple AI user step runs with `--user-only`. pnpm's guard accepts `.pnpm-store` folders.
- **Stored data.** Unreadable settings load as an existing install's defaults (new cleaners stay
  off), and the damaged blob is kept under `CleanMyMini.settings.v1.unreadable`. A save the
  preferences system silently drops (disk full) is kept and written again after the next clean
  (`retryPendingSave`). History falls back to appending in place, keeps a line it cannot write for the
  next append, and serialises writers with `flock`. Keys and custom cleaners a later version wrote are
  kept on save (`Settings.unknownKeys`, `JSONValue`). One bad trend reading costs only itself.
  Fixtures for every version's settings, history, logs, totals, trend and update record are in
  `StoredDataFixtureTests` and `UpdateRecordFixtureTests`; `StoreDurabilityTests` runs against a full
  disk image when `CMM_FULL_VOLUME` points at one (`hdiutil create -size 2m -fs HFS+ …`).
- **Coordinator.** Estimates never overlap a clean (`settleEstimates` before a run starts); a clock
  set back ends a cooldown or snooze that is longer than it could be; a stale question is never run
  after Not now (`PendingRun.id`); Clean all now and Run hold `runInProgress` from the click; a
  question started by hand and left unanswered for an hour counts as Not now
  (`manualQuestionLimit`), so it cannot block automatic cleaning for good. `holdForUpdate` stops any
  clean or preview from starting while the updater swaps the bundle.
- **Control channel.** The server notices a client that went away (`ControlClientWatch`), so
  `clean --wait` stops waiting after Ctrl-C; a full server's `busy` answer reaches the command.
- **Updater.** `ZipArchive.checkLocalRecords` checks every local header against the central
  directory (name, method, sizes, CRC, inflated in memory with a cap) before `ditto` runs, so an
  archive cannot unpack to more than it announces. The relaunch waits until the app is idle; a failed
  swap-back keeps the staging folder.
- **Welcome.** Shown at launch only to a fresh install: also not when settings or a launched version
  were stored before this launch. (Replaced in 1.0 build 11: the welcome opens once on every Mac
  until `welcomeDone.v1` is set, and `--print-status` says `welcome seen` or `not shown yet`.)
- **Panel.** It never gets taller than the screen under the menu bar: `MenuBarController.fitPanelToScreen`
  gives the rows `PopoverUIState.rowsRoom`, and compact rows scroll when they need more. Return no
  longer presses Clean all now (the panel is key when it opens).
- **Accessibility.** Decorative symbols are hidden from VoiceOver, every icon button has a label, the
  running stage in the log stays a button, titles are headings, the menu bar item says when the app
  is asking or space is low, VoiceOver hears a clean start and end and a question appear
  (`announceChange`), Escape closes the welcome and What's new, Reduce Motion also stops the popover's
  and the lists' animations, and coloured text uses `Color.freedText` / `Color.warningText` (darker in
  light mode, about 4.5:1). Larger text: macOS does not offer Dynamic Type to apps like this one, so
  sizes are fixed; every pane's content sits in a scroll view (About too, since 0.9), so a pane that
  ever outgrows the window scrolls instead of being cut off (`SettingsLayoutTests.testLargerTextScrollsInsteadOfClipping`).

### 1.0

No features. The low-risk items 0.9 left open:

- **Mole whitelist at launch**: see "Mole" below (`MoleLaunchLeftoverTests`).
- **`--json` errors and read timeouts** of the command: see "Command line and Shortcuts"
  (`CLITests.testJSONErrorOfTheCommandItself`, `testReadOnlyCommandsDoNotWaitForever`,
  `SocketTests.testAClientGivesUpOnAnAppThatDoesNotAnswer`).
- **Log window keys**: after a click on a stage (or Tab to the list), ↑ and ↓ select the stage above
  or below (`LogWindowContent.stage(movedBy:)`, the list is `.focusable()` with its focus ring off;
  the selected row's highlight shows where you are).
- **Welcome**: each step's heading carries an `@AccessibilityFocusState` set 0.25 s after the step
  appears, so VoiceOver starts the new step at its heading (not checked with VoiceOver running:
  turning it on would change this Mac's settings).

Left as known limitations (README › Known limitations): the Settings sidebar's empty rows between
groups for VoiceOver (SwiftUI makes each `Section` of a sidebar `List` a zero-height group row; a
header hidden from accessibility still makes the row, and 19 pt tall; dropping the sections would
lose the gaps between groups), fixed text sizes, the untested Intel slice and other Macs, Mole's
rules mirrored from 1.78, and everything that needs the repository to be public.

### System leftovers (1.1)

Stale temporary, diagnostic, log and cache items (`CleanerID.systemLeftovers`, kind
`.systemLeftovers`, group System, after Apple AI). On for new installs; an install from 1.0 or earlier
gets it off and announced ("New: System leftovers cleaner…"), as 0.4's cleaners were. Its logic is the
`CleanSweep` library (Foundation and Darwin only), which both the app and the root helper link, so the
tests (`CleanSweepTests`) run every rule as the user against fixture folders.

**Stale.** `Settings.systemLeftoversStaleDays` is 1, 7 (default) or 30 (Settings › Cleaner Options;
any other stored value reads as 7). An item is stale only when its modification time, birth time AND
status change time (ctime) are all older (`StaleRule`; never the access time). The ctime is what keeps
a fresh copy with old dates (tar, unzip, `cp -p`, ditto, `rsync -t`; APFS moves the birth time back with
an older modification time) from counting as stale. A folder goes as a whole only when every entry in
it is stale (newest time in the tree). If a top-level entry of a place changed (ctime) more than a day
after "now", the clock went back: nothing is listed or removed and the log says "This Mac's clock looks
wrong" (`ClockCheck`; there is no reliable build date to compare with, so that half is not done). Everything works
from folders opened component by component with `O_NOFOLLOW` (`SafeFS.openDirectory`: a link anywhere
in a base path refuses the place), entries are looked at with `fstatat(AT_SYMLINK_NOFOLLOW)`, other
volumes (`st_dev`) are never entered, and each place has a time budget (preview 10 s, estimate 8 s, run
20 s for the user places; helper 4 s per folder in a dry run, 20 s in a run).

**User part** (`UserTempSweep`, in the app, as the user; the base folders must be owned as expected):
U1 `<temp>/TemporaryItems/NSIRD_*` folders, whole; U2 other top-level entries of `<temp>` (the
`DARWIN_USER_TEMP_DIR`, never `C`/`X`, `/private/tmp` or `~/Library`), except links, sockets, FIFOs,
device nodes, lock files (`*.lock`, `.lock`, `*.lck`, `*.pid`), folders holding a socket or FIFO,
SQLite files and their side files (`*-wal`, `*-shm`, `*-journal`, the database next to one, `*.sqlite`,
`*.db`), names starting with `com.apple.`, names containing a running process's executable name or an
app's bundle identifier (names under four letters only as a whole word), the app's own folders, and
anything not the user's; U3 `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UUID>` folders of the
user whose UUID no device set knows (`simctl list devices -j` from Xcode's own `simctl`, never `xcrun`,
plus the folders of the default, XCTest and Previews device sets; skipped when `simctl` is missing; a
dead simulator's folder always holds its `syslogsock`, so sockets inside are allowed there only).
Anything a process has open is skipped: one `lsof -n -P -w -F pn` pass with `LANG=C` (`OpenFiles.lsof`;
it also sees memory-mapped files and working folders; about 0.2 s here), filtered to the two folders.
lsof escapes names (`\xNN` for non-ASCII bytes, `\n`, `\t`, `\\`, `^X`); `OpenFiles.decode` undoes them and
drops only an exact trailing " (deleted)". When an open path cannot be read back for sure (an unknown
escape, a `^` that may be literal, bytes that are not UTF-8) or does not map exactly onto an entry of
its folder, every entry whose name has non-ASCII or control characters, `\`, `^` or " (" is kept
("could not check whether it is in use"). `-F n0` was tried: it changes the field ends, not the
escaping, so it does not help. If that check
fails or times out (15 s), the user part removes nothing and the log says "could not check what is in
use". `scan` only reads; `remove` deletes fd-relative. Right before the first unlink of a folder the whole
tree is walked again (same device and inode, fully readable, no sockets or FIFOs, every entry still
stale); otherwise nothing in it is touched. Removal does not start unless the time left covers the
tree (2 ms per entry, at least 1 s). Should something still stop it halfway (an entry turning fresh
after that re-check, an error, the time limit), the log says "partly removed" and counts what went.
The folder is not renamed to a private name first: a stop halfway would then leave a remnant under a
name the user never chose. Files with other hard links free nothing and are counted as 0 bytes.

**Root part** (`SystemSweep`, called by the helper's `cleanSystemLeftovers(staleDays:includeLogStore:dryRun:)`;
the helper refuses any age but 1, 7 or 30 with exit code 2 and supplies the root `/` itself). Only
regular files with one link (a hard-linked file is kept), never folders; never `*.plist`, `*.sqlite*`,
`*.db` (also `*.db.*`), `*-wal`, `*-shm`, `*-journal` or `logd*`. Names compare case-insensitively. Base folders must not be links and must be owned by a system account (uid < 500):

| Place | Files | Depth |
|---|---|---|
| `/Library/Logs/DiagnosticReports` | any | 2 |
| `/Library/Logs` (not DiagnosticReports) | `*.log`, `*.log.<n>`, `*.log.gz`, `*.<n>.gz`, `*.<n>.bz2`; never `install.log*`, `wtmp*`, `utmpx*`, `lastlog*` | 3 |
| `/private/var/log` | the same and `*.asl`, `*.asl.gz` | 3 |
| `/Library/Caches` | `*.cache`, `*.tmp`, `*.log` | 5 |
| `/private/var/db/reportmemoryexception/MemoryLimitViolations` | any, at least 30 days old | 2 |
| `/cores` | `core.*` | 1 |
| `/private/var/db/diagnostics/{Special,Signpost,HighVolume}`, only with "Also trim the system log archives" | `*.tracev3` | 1 |

Never `Persist`, `timesync` or `/private/var/db/uuidtext`. The reply is a JSON `SystemSweepReport`: per
folder files and bytes, kept (not stale), skipped (links, special files, other volumes), denied
(EACCES), protected (EPERM, SIP, read-only, locked: counted per reason, never an error, not in the
figure; a dry run as root asks `access(W_OK)` of each folder) and whether the budget ran out. Without
the helper the user part still runs and the log says "System folders: need the root helper". The
Cleaning log has one line per place.

**Mole.** Mole's own system section runs only when a sudo session happens to be cached (the app runs it
without a terminal), so there is no hand-over: the two never own the same pile in practice.

**Updating from 1.0.0.** The helper's protocol is 4. After the bundle swap the old daemon notices its
binary changed and exits within 5 s, and launchd starts the new one at the same path on the next
request. If an old one still answers, it says "3": `XPCRootClient.status` reports it unreachable,
`SystemPermissionChecker` marks it "older version", and `PermissionCenter.publish` re-registers it once
(also when it does not answer at all on the first launch of the new version, `recheckAfterUpdate`).

### Apple AI model bundles and SIP (1.1)

With System Integrity Protection on, `/System/Library/AssetsV2` carries the `restricted` flag and even
root gets EPERM. `ProtectionReason.decide` (CleanSweep; tested in both states) names the reason:
SIP (restricted and SIP on), a secure model image, a read-only file system, a lock flag, or another
refusal. The helper lists protected bundles as one line per reason with a count and caps per-path lines
at 40; its summary names the real reasons ("99 left alone: 95 protected by System Integrity Protection,
4 secure model images mounted read-only by macOS."). The app asks `SystemIntegrity.modelBundlesRemovable()`
first (`csr_check(CSR_ALLOW_UNRESTRICTED_FS)`, falling back to `csrutil status`, plus the restricted flag
of AssetsV2): when they are protected, the estimate, preview, welcome figure and minimums leave them out
without asking the helper, a clean says so in one line, and Settings › Apple AI Data shows a note. The
power log step treats EPERM the same way ("Left alone: … protected by macOS"), never as an error.

### The Dock icon while a window is open (1.1)

While the welcome, Settings, the Cleaning log or (1.1.1) the update window is open, the app is in the Dock even in "Menu bar only"
(`DockDecision`, pure, `DockDecisionTests`), so the user can always get back to the window; when the
last of them closes (`AppWindows.windowWillClose`, decided on the next turn so one window closing while
another opens does not flicker), the chosen visibility applies again. Nothing is re-fronted then. From 1.1.2 every window the app opens is checked right after (at 0, 0.3 and 0.8 s): if it is not visible on the current Space, in front of other apps' windows and (when asked for) key, it is deminiaturised and brought forward again; dropping the Dock icon brings back a window of the app that is still showing (What's New, the main window). Window and Dock icon events (`window:`, `visibility:` lines) go to the system log in real runs too: `log show --predicate 'subsystem == "com.hetge.CleanMyMini"' --info --last 1h | grep -E 'window:|visibility:'`.

### Test hygiene (1.1)

`Fixtures.tempDir` (CleanUpdateTests) and `makeTempDir` (CleanRunnerTests) register each folder with a
test observer (`TempFolders`) that removes it when the test ends (permissions restored first);
`CleanSweepTests` fixtures use `addTeardownBlock`. A full `swift test` leaves no `CleanUpdateTests-*`,
`CleanRunnerTests-*` or `CleanSweepTests-*` folder behind.

### Status for checking an install

`CleanMyMini.app/Contents/MacOS/CleanMyMini --print-status` prints a report and exits, before any window,
status item or engine is created (`StatusCommand`, rendered by `StatusReport` in CleanEngine): version and
build, free space, every permission's state, whether the root helper answers the read-only `version`
handshake (and with which protocol), what detection found (paths under the home folder as `~`), each
cleaner on, off or unavailable, and a settings summary (levels, timing, automatic cleaning, OrbStack mode,
Apple AI bundles, Mole's Trash setting, `cleaningReviewed`, `welcomeDone`, history count, icon and Show app
in), and since 0.6 the schedule with its next run and the totals (caught up with the history in memory;
nothing is written). It works without `--dry-run`, against the real settings, and is read-only by construction: it writes
no setting, registers nothing, deletes nothing, launches no tool, and does not quit or disturb a copy that
is already running (the single-instance check comes after it). With `--dry-run` it reads the dry-run suite
and honours `--detect`.

### Mole

[Mole](https://mole.fit) (`brew install mole`) is a third-party cleaning CLI. When `mo` (or `mole`)
is found in /opt/homebrew/bin, /usr/local/bin or ~/.local/bin, it runs as the fifth step:
`mo clean`, as you, without a terminal, so it skips its sudo-only section. Its output is shown live
and the size it reports ("Removed: …") is kept next to the app's own free-space measurement. Not
installed: the panel hides the row and Settings › Cleaners shows "Not installed". The estimate is `mo clean --dry-run` (at most every 30 min, and after
a run, and after a Preview); Mole's preview leaves out npm, pnpm, pip and Docker, so it is shown as a
lower bound ("783 MB+").

Mole empties the Trash. With "Leave the Trash alone" on (Settings > Mole, the default),
the app adds `~/.Trash` to `~/.config/mole/whitelist` just before each Mole process and removes
exactly that entry right after (Mole has no per-run option for it). Your own lines are never
changed. If you have no whitelist file, the app creates one for the run with Mole's default entries
and deletes it afterwards. If the entry cannot be written and verified, Mole is not run.

If the app quit or crashed during a Mole run, its lines stay in the whitelist until they are taken
out. Before 1.0 that happened only at the next Mole estimate, preview or run; since 1.0 also at launch
(`ScriptRunner.removeMoleLeftoversAtLaunch`, from `AppEnvironment.cleanUpMoleLeftovers`). It removes
only what the app can prove is its own: a line under one of its marker comments (`entryComment`,
`keepComment`), and a file it created that holds nothing else (`createdComment` and Mole's defaults,
exactly as the installed Mole defines them; if they differ, for example after a Mole update, that file
is left as it is, holding only Mole's defaults). It waits for the runner's Mole gate (so never during
the app's own estimate), then leaves the file alone when the user's process list (`ps -U <uid>`)
cannot be read or shows any Mole process other than `mo --version` / `--help` (an orphaned run of the
crashed app may still count on its lines). A dry run never touches the real whitelist:
`--mole-leftovers-home <dir>` runs the same clean-up on `<dir>/.config/mole/whitelist` and prints
`mole leftovers: none|removed|moleRunning|processesUnknown|notRemoved`.

Power log and the Apple AI model bundles need root. They go through a signed launch daemon
(`CleanMyMiniDaemon`) that you install from the app's settings.

## Build

Needs Xcode and an "Apple Development" or "Developer ID Application" signing certificate.

```
tools/build-app.sh            # release build -> build/CleanMyMini.app (universal, signed, verified)
tools/build-app.sh --debug    # debug build
SIGN_IDENTITY="Apple Development: …" tools/build-app.sh   # choose an identity
```

Release builds are universal (arm64 and x86_64) since 0.9: `swift build --arch arm64 --arch x86_64`
for the app, the daemon and the command; build-app.sh checks each with `lipo -archs` and makes the App
Intents metadata from the arm64 constant values (they are the same for both). `ARCHS=arm64
tools/build-app.sh` builds Apple silicon only; `--debug` builds this Mac's architecture. The app grows
from about 13 to 25 MB (the zip from 4.6 to 8.3 MB). The x86_64 slice has not run yet: this Mac has no
Rosetta, and no Intel Mac has tried it (docs/RELEASE-CHECKLIST.md).

Tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`. The shipped scripts' previews also run there,
in a sandbox (temporary HOME, fake `orbctl`/`docker`/`pnpm` that answer only read-only questions).
`CLEANMYMINI_REAL_PREVIEW=1 swift test --filter RealPreviewTests` runs the real previews of pnpm,
OrbStack (both modes) and Mole on this Mac; they only read. `--filter RealNewPreviewTests` does the
same for Xcode, Homebrew, Docker Desktop and the Trash (with Mole treated as off, so every pile is
listed). `CLEANMYMINI_REAL_SCAN=<report file> swift test --filter RealTempScanTests` lists what System
leftovers' user part would remove from this Mac's temporary folder at 1, 7 and 30 days (`scan` only).
The new scripts' destructive paths are tested only in a sandbox (`NewEmbeddedScriptTests`):
a temporary HOME with fake `xcrun`, `brew`, `docker` and `pgrep` that record every call that would
change something.

The bundle also gets `Contents/Helpers/cleanmymini` (the command) and
`Contents/Resources/Metadata.appintents` (the Shortcuts actions); build-app.sh checks both (identifier,
team and hardened runtime of the command; the four actions in the metadata).

App icon: `Resources/AppIcon.icns` is generated and checked in. Regenerate it with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift tools/make-icon.swift [preview-dir]`.
The artwork is original: line drawings of each Mac with a broom, drawn in CoreGraphics by the tool
(no system icons are read). The same run writes
`Resources/DeviceIcons/AppIcon-<mini|studio|macbook|imac>-<light|dark>.png` (512 px), which
`build-app.sh` copies into the bundle: the app shows the one for the Mac chosen in Settings > General >
Icon inside itself (the About pane, and as the application icon any system alert would use), in its
light ("Paper") or dark ("Night") version: Settings > General > App icon style is Automatic (follows the
appearance), Light or Dark. The same image is the Dock icon while the Dock icon is shown. The Finder icon stays the
light Mac mini (changing a signed bundle's icon would break its signature); its 16 and 32 px sizes use
a simplified drawing. With a preview directory, the tool also copies every iconset PNG there.

Menu bar icon: it draws the Mac the app runs on (Automatic: the `product-name` of
IODeviceTree:/product, e.g. "Mac mini (2024)", then `hw.model`; a Mac Pro or unknown model gets
the Mac mini), or the one chosen under Settings > General > Icon. Contact sheets of its frames:
`CLEANUI_ICON_SHEET=/tmp/icon/contact.png CLEANUI_ICON_DEVICES=all swift test --filter MiniIconContactSheet`
(`contact.png` is the Mac mini, `contact-studio.png` etc. the others).

README icon GIFs: `docs/images/icon-<mini|studio|macbook|imac>.gif` are drawn by the real animator (driven
by a manual clock, sampled at 20 fps) and renderer (scaled up as vector art, dark-appearance colours on a
dark rounded tile). The 12.2 s loop: fine, getting low, critical, a clean, the happy ending. Regenerate with
`CLEANUI_ICON_GIFS=docs/images DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter MiniIconReadmeGIFs`
(about 20 s; the script, tile and sizes are at the top of `Tests/CleanUITests/MiniIconReadmeGIFs.swift`).
The output is deterministic, so unchanged art gives byte-identical files.

Show app in (Settings > General): Menu bar only (default; Info.plist keeps `LSUIElement`), Menu bar and
Dock, or Dock only. The Dock icon is the regular activation policy, set live; switching back to accessory
re-fronts the window the user was in. Dock only removes the status item (and stops its icon timers);
clicking the Dock icon then opens the main window (the popover's content in a titled window,
`AppWindows.Kind.main`, ⌘W closes it), which also opens at launch. With a status item, clicking the
Dock icon opens the popover. The Dock icon's menu has the free space, Clean Now (the popover's "Clean all
now"; disabled while cleaning or asking) and Settings…. There is no "neither": an unknown stored value
reads as Menu bar only.

## Install

```
tools/build-app.sh --install  # copies to /Applications/CleanMyMini.app, quitting a running copy
```

Open it from /Applications, then in Settings install the root helper and approve it in
System Settings > General > Login Items.

## Releasing

`tools/release.sh` builds `build/release/CleanMyMini-<version>.zip` and a `.sha256` next to it, using
`tools/build-app.sh`, and with `--publish` creates the GitHub release `v<version>` on the `origin` repo.

```
tools/release.sh --dry-run                    # print every step; changes nothing
tools/release.sh                              # build the zip; print the gh command it would run
tools/release.sh --version 0.2.0 --build 2    # set the version in Resources/Info.plist first
tools/release.sh --publish                    # build and create the GitHub release
tools/release.sh --unnotarized                # skip notarisation (zip named -unnotarized)
```

The version is `CFBundleShortVersionString` (and `CFBundleVersion`) in `Resources/Info.plist`.

Each notarised build also rewrites `version` and `sha256` in `packaging/homebrew/cleanmymini.rb`
(step 6b; commit it with the release; `--publish` tolerates that one file being changed). The cask is
not submitted while the repository is private; `docs/RELEASE-CHECKLIST.md` lists what going public
takes (history without the early icon, licence, tests on other Macs, the cask).

What the app's updater (0.8) relies on: the release's tag is `v<version>`, its assets are exactly
`CleanMyMini-<version>.zip` (notarised, stapled, `ditto -c -k --keepParent`, one top folder
`CleanMyMini.app`, no symbolic links) and `CleanMyMini-<version>.zip.sha256` (one line as `shasum -a 256`
prints it in the zip's folder: `<64 lowercase hex>  CleanMyMini-<version>.zip`), and it is neither a draft
nor a pre-release. The release body is `## What's new in <version>`, this version's CHANGELOG entry, then
`## Install` and the install steps (release.sh writes it from CHANGELOG.md; `--publish` refuses without an
entry); the app shows what comes before `## Install`. A `-unnotarized` zip is never offered in one click.
Updates start working without a new build on the day the repository (its releases) becomes public. `--publish`
refuses to run with uncommitted changes, with HEAD not pushed to origin, with a new `--version`/`--build`
(commit and push the bump first), or when the tag or release already exists.

Release builds are notarised in one of two ways, chosen automatically:

- **Xcode account (default).** Needs only the Apple account of team 7T4C477WWF signed in to Xcode >
  Settings > Accounts, with a role that may use Developer ID (Account Holder or Admin). After
  `tools/build-app.sh` signs the app with the local identity, the script wraps it in a minimal
  `build/release/xcode/CleanMyMini.xcarchive` and runs `xcodebuild -exportArchive -allowProvisioningUpdates`
  with method `developer-id`, destination `upload` and automatic signing: Xcode re-signs the app and the
  daemon with a cloud-managed "Developer ID Application" certificate (hardened runtime, secure timestamp)
  and uploads it to the notary service. The script then retries `xcodebuild -exportNotarizedApp` every
  20 s (up to `NOTARY_TIMEOUT`, default 1800 s) until Apple returns the notarised, stapled app, puts it in
  `build/CleanMyMini.app`, and checks it with `stapler validate`, `spctl` and `codesign` (Developer ID
  authority, identifiers, team, runtime, timestamp) before zipping. No local Developer ID certificate or
  notarytool credentials are needed. A rejected or slow submission shows up in Xcode > Window > Organizer.
- **notarytool.** Used instead when a local "Developer ID Application" identity is in the keychain
  (`SIGN_IDENTITY` overrides) and the notarytool keychain profile `NOTARY_PROFILE` (default
  `cleanmymini-notary`) exists: build-app.sh signs with Developer ID, then `notarytool submit --wait`,
  `stapler staple`, `stapler validate` and `spctl`. Setup: create the certificate (Xcode > Settings >
  Accounts > Manage Certificates > + > Developer ID Application), then store an app-specific password:
  `xcrun notarytool store-credentials cleanmymini-notary --apple-id <your Apple ID> --team-id 7T4C477WWF --password <app-specific password>`.

`--unnotarized` skips notarisation: the zip is named `-unnotarized` and published as a pre-release whose
notes explain how to get past Gatekeeper (Privacy & Security > Open Anyway).

The command (`Contents/Helpers/cleanmymini`, identifier `com.hetge.CleanMyMini.cli`) is checked the
same way after the export: Developer ID, team, identifier, hardened runtime and timestamp; then that it
runs (`--version`) and that `Metadata.appintents` is still in the bundle.

The daemon accepts the app by identifier, an Apple anchor and the team ID (not the certificate type),
so a Developer ID-signed app keeps talking to its Developer ID-signed daemon. Builds from
`tools/build-app.sh --install` stay "Apple Development"-signed; an installed copy should come from one
source at a time, since the registered daemon is the one inside the installed app.

Publishing also needs `gh auth login` with access to the repository.

Then `tools/release.sh --publish`.

## Launch flags

Run the binary directly: `CleanMyMini.app/Contents/MacOS/CleanMyMini <flags>`.

| Flag | Effect |
|---|---|
| `--dry-run` | Nothing is cleaned. Each step prints fake output for about 2 s (Mole: canned lines of a real `mo clean --dry-run`, about 11 s, and a canned 783.1MB estimate; Mole is never started). A Preview prints canned listings shaped like the real ones, with the `--simulate-estimates` figures (or canned ones); nothing on the Mac is read. The root helper and launch at login are not changed. Settings use the `com.hetge.CleanMyMini.dryrun` defaults suite; history goes to `$TMPDIR/CleanMyMini-dryrun/`. |
| `--simulate-free-gb N` | Pretend N GB are free. With `--dry-run`, the figure rises by each cleaner's estimate (or 1 GB) after every step. **Without `--dry-run` this triggers REAL cleaning.** |
| `--probe-busy orbstack,pnpm` | Dry run only: report these cleaners busy so the app asks. |
| `--tick-seconds N` | Dry run only: check every N seconds instead of 60/15. |
| `--icon-device auto\|mini\|studio\|macbook\|imac` | Dry run only: the Icon setting starts on that choice (kept in the dry-run defaults suite). |
| `--icon-style auto\|light\|dark` | Dry run only: the App icon style setting starts on that choice (kept in the dry-run defaults suite). |
| `--show-in both\|menubar\|dock` | Dry run only: the Show app in setting starts on that choice (kept in the dry-run defaults suite). |
| `--switch-show-in dock,both,menubar` | Dry run only: from 2 s after the first `--open-window`, change Show app in to each value 5 s apart (Settings made key first, as after a click in its picker); `switch:` lines on stderr report the activation policy, the status item and whether Settings stayed in front and key. |
| `--icon-tour` | Dry run only: the menu bar icon plays every state in a loop (clean, happy ending, worried, sad, failed clean with dust, stopped clean); the free-space text follows the tour. |
| `--open-popover` | Dry run only: show the popover about 1 s after launch (screenshots). |
| `--reopen-popover-after N` | Dry run only: N s after launch, close the popover and open it again 1 s later. |
| `--open-window settings,permissions,log` | Dry run only: open these windows 3 s after launch, 2 s apart, as the popover's buttons do. `permissions` (or any pane name) opens Settings on that pane; `log` opens the cleaning log following the current run; `main` opens the main window (Dock only's window). |
| `--open-window-after N` | Dry run only: open the first `--open-window` window after N s instead of 3. |
| `--open-log <cleaner>` | Dry run only: at the `--open-window-after` time, open the log window on that cleaner, as its row's log button does. |
| `--run-single <cleaner>` | Dry run only: run that cleaner alone 3 s after launch (`--run-single-after N` to change). |
| `--first-preview needed\|seen` | Dry run only: start as a new install (the first clean shows a preview, automatic cleaning waits; the history starts empty, in `$TMPDIR/CleanMyMini-dryrun-fresh/`) or as one that has been reviewed. Kept in the dry-run suite. |
| `--open-preview all\|<cleaner>` | Dry run only: at the `--open-window-after` time, start a Preview of every enabled cleaner or of one, as the panel's Preview and eye buttons do (the log window opens on it). |
| `--show-script <cleaner>` | Dry run only: at the `--open-window-after` time, open Settings › Cleaners with that cleaner's script viewer. |
| `--orb-mode prune\|fullReset\|confirmFirst` | Dry run only: the OrbStack mode the dry run starts with (kept in the dry-run suite). |
| `--dry-run-log-lines N` | Dry run only: each cleaner prints N lines at 200 lines/s (log window performance check). |
| `--dry-run-fail appleAI,pnpm` | Dry run only: these cleaners end with a failure. |
| `--dry-run-unavailable mole` | Dry run only: these cleaners report "not installed" and are hidden. |
| `--settings-tab cleaners` | Dry run only: the Settings window opens on that pane: `general`, `disk`, `automatic`, `cleaners`, `developer`, `custom`, `options`, `appleAI`, `orbstack`, `mole`, `permissions`, `history`, `updates`, `about` (case-insensitive). |
| `--cleaners defaults\|all\|none\|xcode,trash,…` | Dry run only: the cleaners switched on when the dry run starts (kept in the dry-run suite); `defaults` is a new install's set. |
| `--new-cleaners-note all\|none\|xcode,homebrew,…` | Dry run only: stage the note an update shows for new cleaners it left off (as after an upgrade from 0.3); `all` is the four of 0.4. |
| `--mole-leave-trash on\|off` | Dry run only: Mole's "Leave the Trash alone" setting the dry run starts with. |
| `--settings-search trash` | Dry run only: the Settings sidebar search starts with this text. |
| `--settings-reveal moleLeaveTrash` | Dry run only: shortly after the first `--open-window`, open that setting's pane and highlight its row (held 30 s for screenshots). Names are the `SettingID` cases in `Sources/CleanUI/SettingsCatalog.swift`. |
| `--settings-check` | Dry run only: with Settings open, measure every pane for scrolling and drive the sidebar search with synthesized keys (⌘F, typing, arrows, Return, Esc) and the app menu's About item; one `settings-check:` line each on stderr. Steps run one after another; each pane is laid out and measured twice, and a figure that changed between the two is marked `UNSTABLE` (0.9: before, a pane could be credited with the previous pane's height). "spare N pt" is the room left; About fills the pane by design (its content is checked in `SettingsLayoutTests.testAboutFitsTheRealWindow`). `SettingsLayoutTests` takes 7 pt off its offscreen window's room (`realWindowShortfall`), so it is as strict as the real window. |
| `--window-cycle-check [a,b,c,d,e,f,g]` | Dry run only (1.1.2): opens and closes windows through the paths a user's clicks take (the menu bar item's action, the popover's Settings, Review… and log buttons, the close button) and after every step prints one `window-cycle: PASS\|FAIL` line with the activation policy, whether the app is active, the frontmost app, and per window visible/key/minimised/on the active Space plus the window server's verdict (on screen, under which other app's window). Ends with a summary and exits 1 when a step failed. a) Settings ×4 with 0.2/1/3 s pauses; b) a dry-run clean of the Trash, then the log and Review…; c) log and Settings open together, closed in each order; d) a) and c) with Finder made frontmost before each click; e) a minimised window and one left behind another app, asked for again; f) only What's New at launch (with `--whats-new`; start the app in the background, e.g. from a detached shell or `open -n -g` on a copy, to mimic an update's relaunch); g) waits for another app to be frontmost (e.g. a test window of your own in full screen), then opens Settings and the log over it. No value or `all`: a to e. Use `--show-in menubar --control-socket off`. It shows windows on screen for about a minute. |
| `--data-dir <absolute dir>` | Dry run only (0.9): a fresh install in a folder of its own: settings in `<dir>/defaults.plist` (a defaults suite of its own, not `com.hetge.CleanMyMini.dryrun`) and history, totals and trend in `<dir>`. A new folder is a truly fresh install; `--print-status --dry-run --data-dir <dir>` reads it. |
| `--no-stall-monitor` | Dry run only (0.9): no 50 ms main-thread probe (the `main thread: worst stall` lines), to measure idle CPU and wake-ups as a release build has them. |
| `--appearance light\|dark` | Dry run only: force the app's appearance (screenshots). |
| `--welcome` | Dry run only: open the welcome about 1 s after launch (a dry run never opens it by itself, unless `--welcome-auto`). Closing it sets `welcomeDone.v1` in the dry-run suite. |
| `--welcome-auto` | Dry run only (1.0 build 11): decide at launch whether the welcome opens as a real launch does: once per Mac, until `welcomeDone.v1` is set in the dry run's defaults (the older `welcomeDone`, history and a preview seen do not keep it closed). With it, `--welcome-step` and `--welcome-walk` no longer force the welcome open. A `welcome: opens\|stays closed at launch (…)` line says what was decided; What's new never opens at a launch that opens the welcome. Use with `--data-dir` to stage an earlier install (e.g. `defaults write <dir>/defaults CleanMyMini.lastLaunchedVersion 0.9.0`). |
| `--welcome-step N` | Dry run only: open the welcome on step N (1 welcome, 2 found on this Mac, 3 permissions, 4 preview: starts the preview). Implies `--welcome`. |
| `--welcome-walk N` | Dry run only: with the welcome open, press Continue every N s and Done once its preview has finished; `welcome walk:` lines report the step, whether the window is key, detection and unavailable cleaners. Implies `--welcome`. |
| `--detect xcode,homebrew,…\|none\|all` | Dry run only: detection finds exactly these tools (`xcode`, `homebrew`, `pnpm`, `npm`, `bun`, `yarn`, `orbstack`, `docker`, `mole`); nothing on the Mac is looked at. `none` is a Mac with no developer tools: only the power log and Apple AI data can run. |
| `--control-socket <path>\|off` | Dry run only: the control socket listens there (tests: always give one, so a test never talks to another copy); `off`: no channel. A dry run's default is `$TMPDIR/CleanMyMini-dryrun-control/control.sock`, never the real app's. Talk to it with `cleanmymini --socket <path> …` (or `--dry-run` for the default). `control: …` lines on stderr show each request and its exit code. |
| `--cli-install-dir <dir>` | Dry run only: Settings › General › Command line tool links into that folder (default `$TMPDIR/CleanMyMini-dryrun-bin`), never `/usr/local/bin` or `~/.local/bin`. |
| `--mole-leftovers-home <dir>` | Dry run only (1.0): at launch, take the lines a crashed run left in `<dir>/.config/mole/whitelist` out, as a real launch does with `~/.config/mole/whitelist`; `mole leftovers: …` on stderr says what was found and done (and which Mole process held it back). Without it a dry run does not look at any whitelist. |
| `--show-cli-install` | Dry run only: at the `--open-window-after` time, open Settings › General with the command line tool's Install sheet. |
| `--print-status` | Print the read-only status report and exit (see "Status for checking an install"). Works without `--dry-run`. |
| `--custom-cleaners <file>\|none` | Dry run only: the user's own cleaners the dry run starts with, all switched on (kept in the dry-run suite): a JSON list of cleaners (ids as given, e.g. `tools/fixtures/custom-cleaners.json`) or a recipe (ids `custom-1`, `custom-2`, …). Their runs and previews are canned; nothing is read or run. |
| `--custom-edit <id>\|new\|minimums\|import:<file>` | Dry run only: at the `--open-window-after` time, open Settings › Your Cleaners with that cleaner's editor (or a new one), Cleaner Options with the minimums sheet, or the review of a recipe file. |
| `--now <ISO date>` | Dry run only: the engine's clock starts at that moment (`2027-01-03T02:59:30` is local time; a `Z` or offset is honoured) and runs on in real time; with `--tick-seconds N` the checks come every N s. Schedules, the trend, history dates and the demo fixtures follow it. `--print-status --dry-run --now …` reports the schedule's next run as of then. |
| `--schedule weekly:sun:03:00\|monthly:1:03:00\|off` | Dry run only: the schedule the dry run starts with, as if switched on at the (`--now`) start: only slots from then on are owed. |
| `--schedule-last <ISO date>` | Dry run only: the latest scheduled slot already dealt with, to stage a missed clean (a date before the last slot: it runs once at launch). |
| `--history-fixture demo\|<file.jsonl>` | Dry run only: start with this history in a folder of its own (`$TMPDIR/CleanMyMini-dryrun-fixture/`, emptied first); the totals are built from it as on a first 0.6 launch. `demo` makes up about 40 weeks of cleans ending now (weekly scheduled cleans, one low-space clean after a large download three weeks ago, a few by hand; Xcode and Homebrew left to Mole), ending at the free space the dry run starts with. |
| `--trend-fixture demo\|<file.json>` | Dry run only: start with these free-space readings (`{"samples":[{"t":<unix seconds>,"free":<bytes>,"c":true}]}` or a bare list); `demo` matches the demo history. |
| `--probe-processes Xcode,java` | Dry run only: the activity probe reports these process names as running (custom busy rules by name; Mole's Xcode check, so the Xcode step takes derived data). Also replaces the real probe, so images do not depend on what runs on the Mac. |
| `--update-feed <file.json>\|http://127.0.0.1:<port>/<path>` | Dry run only: read the release JSON (GitHub's shape) from there instead of GitHub; its downloads must be in the same folder or on the same server (http allowed only there, no redirects). Every check of the download stays as it is. Checks at every launch. |
| `--update-current-version X.Y.Z` | Dry run only: the updater acts as if this copy were that version (also for "What's new"). |
| `--update-allow-any-location` | Dry run only: a copy outside Applications, or a development build, may still update itself in one click (to test the swap in a scratch folder). The download's checks are not changed. |
| `--update-auto-install N` | Dry run only: press Update N s after an offer appears. |
| `--update-check-now` | Dry run only: press Check Now at the `--open-window-after` time (shows "Could not check" states). |
| `--update-step-delay N` | Dry run only: wait N s after the download is verified, before installing (screenshots of the progress). |
| `--whats-new` | Dry run only: open the "What's new" window about a second after launch. |
| `--update-offer X.Y.Z` | Dry run only (1.1.1): stage an offer of that version as if a check had found it (notes: that version's entry of the bundled CHANGELOG, else two sample lines); no feed is asked at this launch. Use with `--update-current-version` lower than it. The update window opens by itself 2.5 s after launch, the marker and the panel line show. A development build outside Applications shows the release-page-only state; add `--update-allow-any-location` for the Update button. `--open-window update` opens the window by hand. |
| `--update-fail verify\|network` | Dry run only (1.1.1): Update fails at once, as refused by the checks (`verify`) or as a network failure, so the failed states can be seen (with `--update-auto-install N`). |

In dry run, popover sizes and window openings are printed to stderr (`popover: …`, `window: …`), as are
the app icon file (`app icon: …`), visibility changes (`visibility: …`), Dock clicks (`reopen: …`), the
main menu's items (`menu: …`), and
every 5 s the worst main-thread delay (`main thread: worst stall …`). Dry-run cleaner logs are kept in memory only.

Example: `build/CleanMyMini.app/Contents/MacOS/CleanMyMini --dry-run --simulate-free-gb 3 --tick-seconds 2`

## Where things live

- Settings: user defaults of `com.hetge.CleanMyMini`, key `CleanMyMini.settings.v1` (JSON; 0.2 added
  `cleaningReviewed`; 0.4 added `trashMinAgeDays` and `newCleanersNotice`; 0.5 added `customCleaners`,
  `minimumBytes`, `xcodeKeepDerivedDays`, `brewPruneDays`, `pnpmKeepStore` and `moleKeepPaths`, all
  optional; a missing `orbMode` means the
  full reset; cleaner ids are strings, unknown ones are kept); the menu bar
  icon's Mac: key `iconDevice` (`auto`, `mini`, `studio`, `macbook`, `imac`); App icon style: key
  `iconStyle` (`auto`, `light`, `dark`); Show app in: key `showIn` (`both`, `menubar`, `dock`). Unknown
  values read as the default (Automatic; Menu bar only). Dry runs keep all three in `com.hetge.CleanMyMini.dryrun`.
  The welcome was closed once: key `welcomeDone` (Bool) in the same domain.
  A settings blob that could not be read is kept once under `CleanMyMini.settings.v1.unreadable` (0.9).
  Dry runs no longer save the Cleaning log window's frame (it went to the real domain before 0.9).
- History: `~/Library/Application Support/CleanMyMini/history.jsonl` (the newest 500 cleans); next to it
  `totals.json` (running totals, 0.6) and `trend.json` (free space about hourly, 90 days, 0.6). Dry runs
  use `$TMPDIR/CleanMyMini-dryrun/` (or `-fixture/` with the fixture flags). Settings 0.6 added `schedule`
  and `scheduleLastSlot`; history and logs may now say `"trigger":"scheduled"`, which a version before
  0.6 cannot read (it skips those lines; everything else still loads).
- Updates (0.8): `Settings.checkForUpdates` in the settings blob; the updater's own record in key
  `CleanMyMini.updates.v1` (JSON: last attempt and check, failures, rate-limit end, ETag and body of the
  last answer, the offer, skipped, notified and "later" versions); `CleanMyMini.lastLaunchedVersion`;
  hidden `updatesIncludePrereleases` (Bool). Dry runs keep them in the dry-run suite. An update's staging
  folder is the system's item-replacement folder on the app's volume, deleted when it ends.
- Control socket (0.7): `~/Library/Application Support/CleanMyMini/control/control.sock` (folder 0700,
  socket 0600), removed when the app quits; dry runs `$TMPDIR/CleanMyMini-dryrun-control/`. History and
  logs may say `"trigger":"commandLine"` or `"shortcut"`, which a version before 0.7 skips.
- Last log of each cleaner (shown in the Cleaning log window): `~/Library/Application Support/CleanMyMini/logs/<cleaner>.json`
- Logs: `log stream --predicate 'subsystem BEGINSWITH "com.hetge.CleanMyMini"'`

## Uninstall

1. In CleanMyMini Settings, remove the root helper first (this unregisters the daemon), and the
   command line tool's link (Settings › General) if it was installed.
2. Turn off Launch at login, or remove it in System Settings > General > Login Items.
3. Quit the app and delete `/Applications/CleanMyMini.app`.
4. Optionally: `rm -rf ~/Library/Application\ Support/CleanMyMini` and
   `defaults delete com.hetge.CleanMyMini`.

## Screenshots

The README images in `docs/images/` (`popover-light`, `popover-dark`, `cleaning`, `ask`, `log`,
`preview`, `script`, `settings-general`, `settings-cleaners`, `settings-developer`, `settings-custom`,
`settings-orbstack`, `settings-permissions`, `settings-automatic`, `settings-updates`, `history`, `about`, `welcome`; not the `icon-*.gif`) come from
dry-run instances of the debug build, one window each, captured by window id (`screencapture -l -o`, no
shadow) and rewritten as 256-colour sRGB PNGs by `tools/quantize-png.swift`:

```
tools/screenshots.sh                 # build (debug), then capture all eighteen
tools/screenshots.sh --no-build ask  # recapture some, by name
```

Needs Screen Recording permission for the terminal; look at every image before committing (Settings
shows this Mac's real permission status and disk size; the light popover's material shows a blur of
whatever is behind it). Two dry-run-only flags exist for it:

| Flag | Effect |
|---|---|
| `--simulate-estimates powerlog=1.5,appleAI=2.3,xcode=9.4,pnpm=3.8,orbstack=7.2` | Dry run only: these cleaners show that estimate (GB, decimal) instead of measuring this Mac; with `--simulate-free-gb` the free space rises by it after the step. |
| `--preview-real systemLeftovers` | Dry run only (1.1): that cleaner's Preview is its real, read-only listing (`ScriptRunner.preview` → `UserTempSweep.scan`, and the root helper's dry run when it is enabled) instead of canned lines. Only System leftovers accepts it. |
| `--apple-ai-protected` | Dry run only (1.1): act as on a Mac whose System Integrity Protection guards Apple AI's model bundles (the note in Settings › Apple AI Data). The runner still asks this Mac. |
| `--dry-run-hold appleAI` | Dry run only: that cleaner pauses 60 s after its first output line (a step in progress). |

`--appearance` also sets the popover's appearance (NSPopover otherwise follows the menu bar), and
The script fakes detection (`--detect xcode,homebrew,pnpm,npm,orbstack,docker,mole`) and the running
processes (`--probe-processes Finder`), starts with a new install's cleaners (`--cleaners defaults
--new-cleaners-note none`) and no cleaners of your own (`--custom-cleaners none`; the `settings-custom`
image loads `tools/fixtures/custom-cleaners.json`), so the images do not depend on what is installed
or running on the Mac that takes them or on earlier dry runs. The panels, `settings-automatic`,
`history` and `about` use `--history-fixture demo --trend-fixture demo --schedule weekly:sun:03:00`:
made-up but plausible figures, not this Mac's. `--probe-busy` reasons are worded like the real probe's ("pnpm install is running, started by Claude Code.").
