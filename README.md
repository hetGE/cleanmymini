# CleanMyMini

A macOS menu bar app (no Dock icon) that watches free disk space. When free space stays
under the threshold (5 GB by default) for two readings, it runs four cleaners in order:
power log, Apple AI data, pnpm store, OrbStack. If OrbStack or pnpm look busy (running
containers, a docker command or a pnpm install, possibly started by an agent), it asks
first and offers Clean everything / Skip busy / Not now. The popover shows each step as it runs.

Power log and the Apple AI model bundles need root. They go through a signed launch daemon
(`CleanMyMiniDaemon`) that you install from the app's settings.

## Build

Needs Xcode and an "Apple Development" or "Developer ID Application" signing certificate.

```
tools/build-app.sh            # release build -> build/CleanMyMini.app (signed, verified)
tools/build-app.sh --debug    # debug build
SIGN_IDENTITY="Apple Development: …" tools/build-app.sh   # choose an identity
```

Tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`

App icon: `Resources/AppIcon.icns` is generated and checked in. Regenerate it with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift tools/make-icon.swift [preview.png]`.
The Mac mini artwork is Apple's system icon, read from CoreTypes.bundle at run time. That is
fine for personal use; do not redistribute the app or the icon.

## Install

```
tools/build-app.sh --install  # copies to /Applications/CleanMyMini.app, quitting a running copy
```

Open it from /Applications, then in Settings install the root helper and approve it in
System Settings > General > Login Items.

## Launch flags

Run the binary directly: `CleanMyMini.app/Contents/MacOS/CleanMyMini <flags>`.

| Flag | Effect |
|---|---|
| `--dry-run` | Nothing is cleaned. Each step prints fake output for about 2 s. The root helper and launch at login are not changed. Settings use the `com.hetge.CleanMyMini.dryrun` defaults suite; history goes to `$TMPDIR/CleanMyMini-dryrun/`. |
| `--simulate-free-gb N` | Pretend N GB are free. With `--dry-run`, the figure rises by each cleaner's estimate (or 1 GB) after every step. **Without `--dry-run` this triggers REAL cleaning.** |
| `--probe-busy orbstack,pnpm` | Dry run only: report these cleaners busy so the app asks. |
| `--tick-seconds N` | Dry run only: check every N seconds instead of 60/15. |
| `--open-popover` | Dry run only: show the popover about 1 s after launch (screenshots). |
| `--reopen-popover-after N` | Dry run only: N s after launch, close the popover and open it again 1 s later. |
| `--open-window settings,permissions,log` | Dry run only: open these windows 3 s after launch, 2 s apart, as the popover's buttons do. `log` opens the cleaning log following the current run. |
| `--open-window-after N` | Dry run only: open the first `--open-window` window after N s instead of 3. |
| `--open-log <cleaner>` | Dry run only: at the `--open-window-after` time, open the log window on that cleaner, as its row's log button does. |
| `--run-single <cleaner>` | Dry run only: run that cleaner alone 3 s after launch (`--run-single-after N` to change). |
| `--dry-run-log-lines N` | Dry run only: each cleaner prints N lines at 200 lines/s (log window performance check). |
| `--dry-run-fail appleAI,pnpm` | Dry run only: these cleaners end with a failure. |

In dry run, popover sizes and window openings are printed to stderr (`popover: …`, `window: …`), and
every 5 s the worst main-thread delay (`main thread: worst stall …`). Dry-run cleaner logs are kept in memory only.

Example: `build/CleanMyMini.app/Contents/MacOS/CleanMyMini --dry-run --simulate-free-gb 3 --tick-seconds 2`

## Where things live

- Settings: user defaults of `com.hetge.CleanMyMini`, key `CleanMyMini.settings.v1`
- History: `~/Library/Application Support/CleanMyMini/history.jsonl`
- Last log of each cleaner (shown in the Cleaning log window): `~/Library/Application Support/CleanMyMini/logs/<cleaner>.json`
- Logs: `log stream --predicate 'subsystem BEGINSWITH "com.hetge.CleanMyMini"'`

## Uninstall

1. In CleanMyMini Settings, remove the root helper first (this unregisters the daemon).
2. Turn off Launch at login, or remove it in System Settings > General > Login Items.
3. Quit the app and delete `/Applications/CleanMyMini.app`.
4. Optionally: `rm -rf ~/Library/Application\ Support/CleanMyMini` and
   `defaults delete com.hetge.CleanMyMini`.
