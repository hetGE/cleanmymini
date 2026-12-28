# CleanMyMini

A macOS menu bar app by hetGE that watches free disk space and wins it back before your Mac runs out.

When free space stays under a threshold (5 GB by default), CleanMyMini runs its cleaners one after
another and shows each step as it happens. If a cleaner's target looks busy — running containers, a
package install, a build, possibly started by a coding agent — it asks before touching anything.

## What it cleans

| Step | What is removed | Needs |
|---|---|---|
| Power log | macOS power log databases | Root helper |
| Apple AI data | Apple Intelligence caches and, optionally, downloaded model bundles | Root helper for model bundles |
| pnpm store | Unreferenced packages in the pnpm store (`pnpm store prune`) | pnpm |
| OrbStack | By default a full reset: images, build cache, containers and volumes. Can be set to keep volumes and machines, or to always ask first | OrbStack |
| Mole | Whatever `mo clean` removes; the Trash is left alone by default | [Mole](https://mole.fit) (`brew install mole`) |

Steps whose tool is not installed are skipped. Each cleaner can be switched off in Settings.

## Features

- **Menu bar monitor.** Free space next to a small animated Mac: calm when all is well, worried
  when space is low, sad when it is critical, sweeping while a clean runs, happy when it worked.
  The icon follows your Mac (Mac mini, Mac Studio, MacBook or iMac) or the one you pick.
- **Menu bar, Dock or both.** Show the app in the menu bar only (the default), in the Dock only
  (the Dock icon opens its window), or in both; the Dock icon has a menu with Clean Now.
- **Light or dark app icon.** The app icon follows the system appearance, or stays light or dark.
- **Automatic cleaning.** Cleans when free space falls under your threshold, with a waiting time
  between cleans and an optional target to stop at.
- **Asks when it should.** If OrbStack, pnpm or a build looks active, you choose: clean everything,
  skip the busy ones, or not now.
- **Live log.** A log window follows every cleaner's output, for the whole run or one step.
- **History.** Every clean is recorded with how much each step freed.
- **Settings with search.** Thresholds, cleaners, OrbStack mode, Mole options, permissions and
  history, all in one window.

## Requirements

- macOS 14 or later
- Xcode, and an "Apple Development" or "Developer ID Application" signing certificate, to build
- Optional: OrbStack, pnpm, Mole — each enables its own cleaner

## Install

### Download

Download the latest zip from the repository's
[Releases page](https://github.com/hetGE/cleanmymini/releases), unzip it and move `CleanMyMini.app` to
`/Applications`. Releases are signed with Developer ID and notarised by Apple. Each release lists its
install steps; builds marked `-unnotarized` (pre-releases) are not notarised, so macOS blocks their first
launch until you click Open Anyway in System Settings > Privacy & Security.

### Build from source

```
git clone git@github.com:hetGE/cleanmymini.git
cd cleanmymini
tools/build-app.sh --install    # builds, signs and copies to /Applications/CleanMyMini.app
```

### Then, either way

1. Open CleanMyMini from `/Applications`. It appears in the menu bar (no Dock icon by default).
2. Open Settings > Permissions and follow each row. The root helper is approved in
   System Settings > General > Login Items.
3. Optionally turn on Launch at login in Settings > General.

## Permissions

The power log and the Apple AI model bundles are owned by the system, so those two steps go through
a small signed launch daemon (`CleanMyMiniDaemon`) that the app registers with macOS. It accepts
requests only from the app, only for a fixed list of paths, and can be turned off in
Settings > Permissions. Everything else runs as you.

## Mole

Mole is a third-party tool and is not bundled; CleanMyMini runs the copy you installed. Mole
normally empties the Trash. With "Leave the Trash alone" on (the default), the app adds `~/.Trash`
to Mole's whitelist for the duration of each run and removes exactly that entry afterwards.

## Uninstall

1. In Settings > Permissions, turn off the root helper.
2. Turn off Launch at login.
3. Quit the app and delete `/Applications/CleanMyMini.app`.
4. Optionally: `rm -rf ~/Library/Application\ Support/CleanMyMini` and
   `defaults delete com.hetge.CleanMyMini`.

## Development

Building, tests, dry-run flags and file locations are in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Status

Private pre-release. Release builds are made with `tools/release.sh` (see
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#releasing)); they are signed with Developer ID and notarised
through the Apple account in Xcode.

## License

© 2026 hetGE. All rights reserved.
