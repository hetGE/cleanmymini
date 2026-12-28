# CleanMyMini — development notes

A macOS menu bar app (no Dock icon by default; see Settings > General > Show app in) that watches free disk space. When free space stays
under the threshold (5 GB by default) for two readings, it runs its cleaners in order:
power log, Apple AI data, pnpm store, OrbStack, and last Mole (if installed). If OrbStack, pnpm or
Mole look busy (running containers, a docker command, a pnpm install, or for Mole any build:
xcodebuild, swift-build, cargo, a pnpm/npm/yarn install or build, a Next/Vite dev server…, possibly
started by an agent), it asks first and offers Clean everything / Skip busy / Not now. The popover
shows each step as it runs.

### Mole

[Mole](https://mole.fit) (`brew install mole`) is a third-party cleaning CLI. When `mo` (or `mole`)
is found in /opt/homebrew/bin, /usr/local/bin or ~/.local/bin, it runs as the fifth step:
`mo clean`, as you, without a terminal, so it skips its sudo-only section. Its output is shown live
and the size it reports ("Removed: …") is kept next to the app's own free-space measurement. Not
installed: the row is hidden. The estimate is `mo clean --dry-run` (at most every 30 min, and after
a run); Mole's preview leaves out npm, pnpm, pip and Docker, so it is shown as a lower bound ("747 MB+").

Mole empties the Trash. With "Leave the Trash alone" on (Settings > Mole, the default),
the app adds `~/.Trash` to `~/.config/mole/whitelist` just before each Mole process and removes
exactly that entry right after (Mole has no per-run option for it). Your own lines are never
changed. If you have no whitelist file, the app creates one for the run with Mole's default entries
and deletes it afterwards. If the entry cannot be written and verified, Mole is not run.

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

The version is `CFBundleShortVersionString` (and `CFBundleVersion`) in `Resources/Info.plist`. `--publish`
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
| `--dry-run` | Nothing is cleaned. Each step prints fake output for about 2 s (Mole: canned lines of a real `mo clean --dry-run`, about 11 s, and a canned 783.1MB estimate; Mole is never started). The root helper and launch at login are not changed. Settings use the `com.hetge.CleanMyMini.dryrun` defaults suite; history goes to `$TMPDIR/CleanMyMini-dryrun/`. |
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
| `--dry-run-log-lines N` | Dry run only: each cleaner prints N lines at 200 lines/s (log window performance check). |
| `--dry-run-fail appleAI,pnpm` | Dry run only: these cleaners end with a failure. |
| `--dry-run-unavailable mole` | Dry run only: these cleaners report "not installed" and are hidden. |
| `--settings-tab cleaners` | Dry run only: the Settings window opens on that pane: `general`, `disk`, `automatic`, `cleaners`, `appleAI`, `orbstack`, `mole`, `permissions`, `history`, `about` (case-insensitive). |
| `--settings-search trash` | Dry run only: the Settings sidebar search starts with this text. |
| `--settings-reveal moleLeaveTrash` | Dry run only: shortly after the first `--open-window`, open that setting's pane and highlight its row (held 30 s for screenshots). Names are the `SettingID` cases in `Sources/CleanUI/SettingsCatalog.swift`. |
| `--settings-check` | Dry run only: with Settings open, measure every pane for scrolling and drive the sidebar search with synthesized keys (⌘F, typing, arrows, Return, Esc) and the app menu's About item; one `settings-check:` line each on stderr. |
| `--appearance light\|dark` | Dry run only: force the app's appearance (screenshots). |

In dry run, popover sizes and window openings are printed to stderr (`popover: …`, `window: …`), as are
the app icon file (`app icon: …`), visibility changes (`visibility: …`), Dock clicks (`reopen: …`), the
main menu's items (`menu: …`), and
every 5 s the worst main-thread delay (`main thread: worst stall …`). Dry-run cleaner logs are kept in memory only.

Example: `build/CleanMyMini.app/Contents/MacOS/CleanMyMini --dry-run --simulate-free-gb 3 --tick-seconds 2`

## Where things live

- Settings: user defaults of `com.hetge.CleanMyMini`, key `CleanMyMini.settings.v1`; the menu bar
  icon's Mac: key `iconDevice` (`auto`, `mini`, `studio`, `macbook`, `imac`); App icon style: key
  `iconStyle` (`auto`, `light`, `dark`); Show app in: key `showIn` (`both`, `menubar`, `dock`). Unknown
  values read as the default (Automatic; Menu bar only). Dry runs keep all three in `com.hetge.CleanMyMini.dryrun`.
- History: `~/Library/Application Support/CleanMyMini/history.jsonl`
- Last log of each cleaner (shown in the Cleaning log window): `~/Library/Application Support/CleanMyMini/logs/<cleaner>.json`
- Logs: `log stream --predicate 'subsystem BEGINSWITH "com.hetge.CleanMyMini"'`

## Uninstall

1. In CleanMyMini Settings, remove the root helper first (this unregisters the daemon).
2. Turn off Launch at login, or remove it in System Settings > General > Login Items.
3. Quit the app and delete `/Applications/CleanMyMini.app`.
4. Optionally: `rm -rf ~/Library/Application\ Support/CleanMyMini` and
   `defaults delete com.hetge.CleanMyMini`.

## Screenshots

The README images in `docs/images/` (`popover-light`, `popover-dark`, `cleaning`, `ask`, `log`,
`settings-general`, `settings-cleaners`, `settings-permissions`, `about`; not the `icon-*.gif`) come from
dry-run instances of the debug build, one window each, captured by window id (`screencapture -l -o`, no
shadow) and rewritten as 256-colour sRGB PNGs by `tools/quantize-png.swift`:

```
tools/screenshots.sh                 # build (debug), then capture all nine
tools/screenshots.sh --no-build ask  # recapture some, by name
```

Needs Screen Recording permission for the terminal; look at every image before committing (Settings
shows this Mac's real permission status and disk size; the light popover's material shows a blur of
whatever is behind it). Two dry-run-only flags exist for it:

| Flag | Effect |
|---|---|
| `--simulate-estimates powerlog=1.5,appleAI=2.3,pnpm=3.8,orbstack=7.2` | Dry run only: these cleaners show that estimate (GB, decimal) instead of measuring this Mac; with `--simulate-free-gb` the free space rises by it after the step. |
| `--dry-run-hold appleAI` | Dry run only: that cleaner pauses 60 s after its first output line (a step in progress). |

`--appearance` also sets the popover's appearance (NSPopover otherwise follows the menu bar), and
`--probe-busy` reasons are worded like the real probe's ("pnpm install is running, started by Claude Code.").
