# CleanRunner and the root daemon

## How each cleaner runs

`ScriptRunner(scriptsDirectory:rootClient:configuration:)` implements `CleanerRunning`.
User scripts run as the logged-in user (the runner refuses if EUID is 0), through the
interpreter named in the script's shebang (so a lost executable bit does not matter),
in their own process group, with stdin = /dev/null, stdout+stderr merged and streamed
line by line, and only PATH, HOME, USER, LOGNAME, LANG, TMPDIR in the environment.
PATH = `/opt/homebrew/bin:/usr/local/bin:$HOME/.orbstack/bin:$HOME/Library/pnpm:/usr/bin:/bin:/usr/sbin:/sbin`.
Timeouts: estimates 30 s (Mole 60 s), pnpm 15 min, orbstack 15 min, appleAI 10 min, mole 15 min; on timeout the
group gets SIGTERM, then SIGKILL 5 s later, and the outcome is `.failed("timed out")`.

| Cleaner | Run | Estimate |
|---|---|---|
| pnpm | `clean_pnpm.sh --all --yes` | `pnpm store path` + `pnpm cache path`, then `du -sk` (nil if pnpm is not found) |
| orbstack | `.fullReset`/`.confirmFirst`: `clean_orb.sh --yes`; `.prune`: `clean_orb.sh --prune --yes` | `du -sk` of `~/Library/Group Containers/*.dev.orbstack/data` + `~/.orbstack/log` (never `~/OrbStack`) |
| appleAI | `clean-appleai.sh --force` (user caches only), then, if `appleAIIncludeModelBundles`, daemon `cleanAppleAIAssets(dryRun:false)`. Daemon not enabled: bundles skipped, `.success`, with an output line. Daemon unreachable: `.failed("root daemon unreachable")` | user paths computed in Swift with the script's globs + daemon dry run when enabled |
| powerlog | daemon `cleanPowerlog(dryRun:false, force:false)`; not enabled: `.skipped("root daemon not enabled")` | daemon dry run; nil when not enabled |
| mole | `mo clean` (first of /opt/homebrew/bin, /usr/local/bin, ~/.local/bin; `mo` then `mole`), timeout 15 min, cwd $HOME, env + `NO_COLOR=1 TERM=dumb`, PATH + `~/.local/bin`. Trash protection first (below); `.failed("Could not protect the Trash; Mole was not run")` if it cannot be verified. Exit 0 = success; `Removed:` (or the operations-log "session ended" line of the child's PID) → `toolReportedBytes` | `mo clean --dry-run`, timeout 60 s, `Potential space:` (decimal units); "already clean" → 0. The coordinator re-runs it at most every 30 min, or after a run that included Mole |

Mole never goes through the daemon and has no per-run option to spare the Trash. With
`Settings.moleLeaveTrash` (default on) the runner, holding a lock so estimate and run never overlap,
adds a marked `~/.Trash` entry to `~/.config/mole/whitelist` (creating the file with Mole's default
entries, read from the installed `lib/core/base.sh`, when there is none), re-reads it, starts Mole,
and afterwards writes back exactly the previous bytes (or deletes the file it created). If the file
changed meanwhile only the app's two lines are removed. With the setting off, any leftover entry
of the app is removed and Mole empties the Trash. Unavailable (not installed) → `availability`
returns "Mole is not installed" and the coordinator hides, never runs and never estimates it.

`clean_orb.sh --prune` (added to the embedded copy): starts OrbStack if stopped, runs
`docker system prune -af` and `docker builder prune -af`, stops OrbStack again only if it
started it (unless `--start`). `--dry-run` works with it. Other modes are unchanged.

## What the daemon validates

`CleanMyMiniDaemon` vends `CleanRootXPC` on Mach service `com.hetge.CleanMyMini.daemon`.

- Client check: at start it reads its own team ID (SecCodeCopySelf → signing info) and
  sets `identifier "com.hetge.CleanMyMini" and anchor apple generic and certificate leaf[subject.OU] = "<TEAM>"`
  on every connection. No team ID (unsigned/ad-hoc) → every connection is refused.
- No path arguments; all paths are constants. It executes no file from the app bundle;
  the logic is Swift, calling only `/bin/launchctl`, `/usr/sbin/lsof`, `/bin/rm` with a fixed environment.
- Powerlog: lstat must show a regular file (symlink/other → refused, exit 1); deletes
  DB + `-wal` + `-shm` only when DB ≥ 1 GiB (or `force`); then kickstart PerfPowerServices
  and SIGTERM holders of the deleted DB (lsof +L1), twice at most. Dry run bytes = what a
  run with the same `force` would remove (0 under the threshold).
- Apple AI: under `/System/Library/AssetsV2`, groups `com_apple_MobileAsset_UAF_(Siri_*|FM_*|IF_Planner*|Photos_MagicCleanup|SafariBrowsingAssistant|SummarizationKitConfiguration|TKModelMessages)`,
  only `*.asset` dirs directly inside or in `purpose_*/`. An item is skipped if it is a
  symlink, its realpath differs from the literal path, or it is not inside the root;
  re-checked just before `rm -rf`. A redirected path, a bundle that changed before removal,
  or an `rm` error other than a protection error → exit 1.
- Protected bundles are not a failure: a "secure" bundle (it holds `.AssetData` or
  `SecureAssetData`, a signed model image macOS keeps mounted read-only) or one on a read-only /
  not-permitted path is left alone, listed as "Left alone", and not counted in the estimate.
  A run that only meets such bundles exits 0 and ends with a summary line, e.g.
  "Removed 14 bundles (558.3 MB). 4 left alone: protected by macOS (secure model images that macOS keeps mounted read-only)."
- One operation at a time (serial queue). Logs to os_log subsystem `com.hetge.CleanMyMini.daemon`.
- `--self-test <fixture>` (refuses as root, refuses /System paths) runs the same selection
  on `<fixture>/AssetsV2` and `<fixture>/powerlog/...`, dry run only. Used by the tests.

## App bundling step must

- Copy `Scripts/embedded/*.sh` to `CleanMyMini.app/Contents/Resources/scripts/` and create
  the runner with `Bundle.main.resourceURL!.appendingPathComponent("scripts")`.
- Copy the daemon binary to `Contents/MacOS/CleanMyMiniDaemon`.
- Copy `Resources/com.hetge.CleanMyMini.daemon.plist` to `Contents/Library/LaunchDaemons/`.
- App bundle identifier exactly `com.hetge.CleanMyMini`, not sandboxed.
- Sign the daemon first (hardened runtime, same Apple Development/Developer ID team as
  the app; its identifier e.g. `com.hetge.CleanMyMini.daemon`), then the app. Both must
  carry a team ID or the daemon refuses every connection. Re-sign after copying scripts.
- Call `RootDaemonRegistration.register()` from the app; the user approves it in
  System Settings > General > Login Items (`openApprovalSettings()`).
