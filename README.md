<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Resources/DeviceIcons/AppIcon-mini-dark.png">
  <img src="Resources/DeviceIcons/AppIcon-mini-light.png" width="128" height="128" alt="CleanMyMini app icon: a Mac mini with a broom">
</picture>

# CleanMyMini

**…or CleanMyStudio. Or CleanMyMacBook. Or CleanMyiMac.**

A menu bar app by hetGE that wins disk space back before your Mac runs out.

[![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-555?logo=apple&logoColor=white)](#requirements)
[![Signed and notarised](https://img.shields.io/badge/Developer%20ID-notarised-2ea44f)](#download)
[![Download from Releases](https://img.shields.io/badge/download-Releases-0969da)](https://github.com/hetGE/cleanmymini/releases)

<table>
  <tr>
    <td align="center"><img src="docs/images/icon-mini.gif" width="180" alt="The Mac mini icon: calm, worried, sad, sweeping, happy"><br><sub><b>Mac mini</b></sub></td>
    <td align="center"><img src="docs/images/icon-studio.gif" width="180" alt="The Mac Studio icon: calm, worried, sad, sweeping, happy"><br><sub><b>Mac Studio</b></sub></td>
    <td align="center"><img src="docs/images/icon-macbook.gif" width="180" alt="The MacBook icon: calm, worried, sad, sweeping, happy"><br><sub><b>MacBook</b></sub></td>
    <td align="center"><img src="docs/images/icon-imac.gif" width="180" alt="The iMac icon: calm, worried, sad, sweeping, happy"><br><sub><b>iMac</b></sub></td>
  </tr>
</table>

The little Mac in your menu bar is *your* Mac, and it lets you know how it feels about its disk.

</div>

## What it does

CleanMyMini sits in the menu bar and watches free space. When it stays under a threshold (5 GB by
default), or on a weekly or monthly schedule if you like, it runs its cleaners one after another:
system leftovers, developer caches, old Trash items, folders of your own, and [Mole](https://mole.fit).
You see each step as it happens.

It is careful by design:

- **It looks before it sweeps.** Preview shows what every cleaner would remove, with sizes, before
  anything is deleted. On a new install the first clean is a preview, and automatic cleaning waits
  until you have seen one.
- **It asks when something is busy.** Running containers, a package install, a build (possibly
  started by a coding agent): it asks first, and you choose to clean everything, skip the busy ones,
  or not now.
- **One owner per pile.** Each cache is cleaned by exactly one step, with the tool's own commands
  where there is one. Nothing is cleaned twice and nothing is guessed.
- **Nothing leaves your Mac.** No account, no analytics; the only network request is the update check
  ([PRIVACY.md](PRIVACY.md)).

## How it feels

The menu bar shows the free space next to a small animated Mac. Its face tells you where things
stand at a glance:

| The Mac | When |
|---|---|
| **Calm**: a plain Mac, no face | There is enough free space. |
| **Worried**: orange, wobbly mouth; now and then it trembles, glances around and sweats a drop | Free space is getting low (under 10 GB by default). |
| **Sad**: red, frowning, with the occasional sigh | Free space is critical (under the cleaning threshold, 5 GB by default). |
| **Sweeping**: a broom brushes the dust off its top | A clean is running. |
| **Happy**: a little hop, a smile and a sparkle | The clean worked and space is back to normal. |
| **Dusty**: red dust left on top | The last clean failed. The next clean sweeps it off. |

The icon is the Mac you have (Mac mini, Mac Studio, MacBook or iMac) or the one you pick. With
Reduce Motion on, it shows still pictures instead of animations.

## In action

<p align="center">
  <img src="docs/images/welcome.png" width="520" alt="The welcome window, Found on this Mac: chips for Xcode, Homebrew, pnpm, npm, OrbStack, Docker Desktop and Mole, and a switch for each cleaner"><br>
  First run: a short welcome finds what is on your Mac, switches on the cleaners that fit, asks for permissions, and ends with a preview.
</p>

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/images/popover-light.png" width="340" alt="The menu bar panel in light mode: free space, each cleaner with its estimate (Xcode and Homebrew say Mole handles this), and a chart of free space over eight weeks with a dot for each clean"><br>Click the icon: free space, what each cleaner could win back, and eight weeks of free space at a glance.</td>
    <td align="center" width="50%"><img src="docs/images/popover-dark.png" width="340" alt="The menu bar panel in dark mode, with the free-space chart and the next scheduled clean in its footer"><br>The same panel after dark. The footer says when the next scheduled clean is.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/cleaning.png" width="340" alt="The panel during a clean: one step done, the next running with live output"><br>Mid-clean: one step at a time, live output, and how much has been freed so far.</td>
    <td align="center" width="50%"><img src="docs/images/ask.png" width="340" alt="The panel asking before cleaning because pnpm and OrbStack are in use"><br>Something looks busy? It asks first: clean everything, skip the busy ones, or not now.</td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/preview.png" width="760" alt="The Cleaning log in preview mode: what each cleaner would free, a total, and a Clean all now button"><br>
  Preview: what each cleaner would remove, with sizes and a total. Nothing is deleted until you click Clean.
</p>

<p align="center">
  <img src="docs/images/log.png" width="760" alt="The Cleaning log window following Mole's output during a clean"><br>
  The Cleaning log follows every cleaner's output, for the whole run or one step.
</p>

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-general.png" width="400" alt="Settings, General: launch at login, the welcome, the command line tool, icon, app icon style, show app in"><br>General: pick your Mac, a light or dark app icon, and where the app shows up.</td>
    <td align="center" width="50%"><img src="docs/images/settings-automatic.png" width="400" alt="Settings, Automatic Cleaning: clean when space runs low, and a weekly schedule on Sundays at 03:00 with its next run"><br>Automatic Cleaning: when space runs low, and on a schedule if you like.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-cleaners.png" width="400" alt="Settings, Cleaners: a switch for each cleaner, and Script… to see what it runs"><br>Cleaners: switch each one on or off, and see what it runs.</td>
    <td align="center" width="50%"><img src="docs/images/settings-developer.png" width="400" alt="Settings, Developer Tools: Xcode, Homebrew, pnpm, OrbStack and Docker Desktop, with the piles Mole handles"><br>Developer Tools: each tool cleaned with its own commands; what Mole already removes is left to it.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-custom.png" width="400" alt="Settings, Your Cleaners: a Gradle cache, Hugging Face models and build logs emptied as folders, and two commands, one not yet run by hand"><br>Your Cleaners: empty a cache folder or run a command of your own.</td>
    <td align="center" width="50%"><img src="docs/images/script.png" width="400" alt="The read-only script viewer showing clean_pnpm.sh"><br>Script…: the exact command and the script behind each step, read-only.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-orbstack.png" width="400" alt="Settings, OrbStack: the cleaning mode, prune by default"><br>OrbStack: prune by default; a full reset is your choice.</td>
    <td align="center" width="50%"><img src="docs/images/settings-permissions.png" width="400" alt="Settings, Permissions: the root helper, notifications, Full Disk Access, launch at login"><br>Permissions: one row per permission, each with what to do.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/history.png" width="400" alt="Settings, History: the total freed since the first clean, per cleaner, and the latest cleans with what started them"><br>History: everything freed so far, per cleaner, and every clean.</td>
    <td align="center" width="50%"><img src="docs/images/settings-updates.png" width="400" alt="Settings, Updates: a newer version with its notes and Update, Release Page, Later and Skip This Version"><br>Updates: a newer version, its notes, and one click to install it.</td>
  </tr>
  <tr>
    <td align="center" colspan="2"><img src="docs/images/about.png" width="400" alt="Settings, About: the app icon, version and the total freed"><br>About.</td>
  </tr>
</table>

## What it cleans

Cleaners run in this order. Only the root helper parts of the first three run as root; everything else runs as you.

| Step | What is removed | Needs |
|---|---|---|
| Power log | macOS power log databases | Root helper |
| Apple AI data | Apple Intelligence caches and, optionally, downloaded model bundles. The bundles can only be removed where macOS allows it: not on a Mac with System Integrity Protection on (the usual case), where they are left alone and not counted | Root helper for model bundles |
| System leftovers | Items neither changed nor created in the last 1 day, 1 week (default) or 1 month: Finder's temporary copies and other stale items in your temporary folder (never anything in use, lock files, sockets or databases), temporary folders of deleted simulators; with the root helper also old crash and diagnostic reports, rotated system logs, `*.cache`/`*.tmp`/`*.log` files in `/Library/Caches` and core dumps (never databases or files with other hard links). Optionally old system log archives. Only files, never folders, in system places | Root helper for the system folders |
| Xcode | Derived data (optionally keeping recent projects'), unavailable simulators, device support except the two newest OS versions (and any used in the last 90 days), simulator caches while no simulator runs. Never archives | Xcode |
| Homebrew | Old versions and cached downloads (`brew cleanup --prune=all`, or `--prune=N`); installed versions stay | Homebrew |
| pnpm store | The package store and pnpm's caches (packages download again when needed), or only `pnpm store prune` and the caches | pnpm |
| OrbStack | By default a prune: unused images, stopped containers, the build cache; volumes and Linux machines stay. A full reset is a choice in Settings | OrbStack |
| Docker Desktop | Unused images, stopped containers, unused networks, the build cache, only while Docker Desktop already runs; never volumes | Docker Desktop |
| Trash | Only items that went to the Trash more than 30 days ago (you choose the age). Off until you turn it on | Full Disk Access |
| Your cleaners | The items inside a folder you chose, or a command you wrote ([below](#your-own-cleaners)) | — |
| Mole | Whatever `mo clean` removes; the Trash is left alone by default | [Mole](https://mole.fit) (`brew install mole`) |

A step whose tool is not installed is left out and shows "Not installed" in Settings.

**One owner per pile.** Mole also clears derived data, old simulators, device support, simulator
caches, Homebrew's cleanup and Docker's build cache. While Mole is on, the app's own step leaves
those to Mole and says "Mole handles this"; with Mole off or missing, the app's step does them. Mole
skips derived data and device support while Xcode is open, so a clean that starts with Xcode open
has the Xcode step take those two and tells Mole to keep them.

**Options, not edits.** The built-in scripts are read-only (Script… shows them). Settings › Cleaner
Options keeps recent Xcode projects' derived data, recent Homebrew downloads or the pnpm store, and
gives any cleaner a minimum: in a clean of several, a step that would free less is skipped ("under
200 MB"). Settings › Mole adds paths for Mole to keep.

> [!WARNING]
> The OrbStack step keeps volumes and Linux machines by default. If you choose **"Full reset —
> deletes volumes"** or **"Full reset, always confirm"** in Settings › OrbStack, a clean deletes all
> containers, images, build cache, **volumes and machines**, local development databases included.
> Use Preview to see what is there.

## Status

1.0, the first public release. What is in it is in [CHANGELOG.md](CHANGELOG.md).

## Install

### Download

Download the latest zip from [Releases](https://github.com/hetGE/cleanmymini/releases), unzip it and
move `CleanMyMini.app` to `/Applications`. Releases are signed with Developer ID and notarised by
Apple, and the app updates itself from then on ([Updates](#updates)).

Or with Homebrew:

```sh
brew install --cask hetge/tap/cleanmymini
```

### Then

1. Open CleanMyMini. It appears in the menu bar (no Dock icon by default) and opens its welcome:
   what it found, permissions, then a preview of what a clean would remove.
2. Anything you skipped is in Settings › Permissions. The root helper is approved in System
   Settings › General › Login Items.
3. To check an install from Terminal: `cleanmymini status` (once the command is installed, below) or
   `/Applications/CleanMyMini.app/Contents/MacOS/CleanMyMini --print-status`. It only reads.

### Requirements

- macOS 14 Sonoma or later, on Apple silicon or Intel (a universal app; so far tested on
  Apple silicon only)
- Optional: Xcode, Homebrew, pnpm, OrbStack, Docker Desktop, Mole; each enables its own cleaner

### Build from source

Needs Xcode and an "Apple Development" or "Developer ID Application" signing certificate:

```
git clone https://github.com/hetGE/cleanmymini.git
cd cleanmymini
tools/build-app.sh --install    # builds, signs and copies to /Applications/CleanMyMini.app
```

## Permissions

The power log, the Apple AI model bundles and the system folders of System leftovers belong to the
system, so those parts go through a small signed launch daemon (`CleanMyMiniDaemon`) that the app
registers with macOS. It accepts requests only from this app, only for a fixed list of paths (the app
sends System leftovers only the age, 1, 7 or 30 days, and the log archive switch), never runs anything
you add, and can be turned off in Settings › Permissions. Without it, System leftovers still cleans
your temporary folder and says the system folders need the helper. Everything else runs as you. The Trash cleaner needs Full Disk
Access for the app, because macOS keeps the Trash private.

## Your own cleaners

Settings › Your Cleaners holds up to 20 cleaners of your own. They run after the built-ins and before
Mole, always as you. Each can be busy while a process you name runs (then the app asks first) and can
have a minimum.

**Empty a folder** removes the items directly inside one folder (the folder stays), optionally only
those not changed for N days or matching a name pattern like `*.log`. The folder is checked when you
save it and again before every preview and run, on its real path with links resolved. Refused, with
the reason shown:

- anything outside your home folder, the home folder itself, and folders directly in it
  (`~/.gradle/caches`, not `~/.gradle`);
- Desktop, Documents, Downloads, Pictures, Movies, Music, Public, Applications and everything in
  them; Dropbox, Google Drive, OneDrive and Box folders; iCloud Drive and `~/Library/CloudStorage`;
- `~/Library` and its folders, except inside Caches, Logs and Developer, and cache folders inside
  Application Support (`Cache`, `CachedData`, `GPUCache`…);
- the Trash, Keychains, `.ssh`, `.gnupg`, `.aws`, `.kube`, `.docker` and other credential folders,
  Xcode archives;
- a repository or a folder inside one (unless you tick "This is a build folder"), a folder with a
  repository one or two levels down, a mount point;
- a folder a built-in cleaner, Mole or another of your cleaners already handles.

Each item is checked again just before it is removed. Links are removed as links, never followed,
and other volumes are never entered.

**Run a command** runs one command line with `/bin/zsh -f -c`, as you, with a time limit and its
output in the log. The app cannot know what a command removes: it warns you, Preview shows only the
command (or a preview command you give), and the command joins automatic cleaning only after you have
run it once by hand without an error. Changing it asks for that again.

**Recipes.** Export… saves cleaners as a small `.cleanmymini-recipe` file to share. Import… always
shows everything a recipe would add before adding it; folders that break a rule are left out, and
imported commands start switched off.

## Command line

Settings › General › Command line tool › Install… links `cleanmymini` into `/usr/local/bin`, or
`~/.local/bin` if that is not writable (no password; the sheet tells you if the folder is not on your
PATH).

```
$ cleanmymini preview
Power log      about 1.5 GB
Xcode          about 9.4 GB
pnpm store     about 3.8 GB  (busy now: pnpm install is running)
Mole           at least 783 MB
Total          at least 15.5 GB
Nothing was deleted.

$ cleanmymini clean --skip-busy
Talking to CleanMyMini 1.0.0 (build 11, pid 812).
  pnpm store      skipped: in use (pnpm install is running)
freed 11.7 GB · 49.8 GB free
```

| Command | What it does |
|---|---|
| `status` | What the app is doing, free space, the last clean, which cleaners are on |
| `free` | Free space on the startup disk |
| `list` | Cleaners by id: on or off, whether they can run here, the estimate |
| `last` | The last clean and what each step freed |
| `preview [ids…]` | What a clean would remove; nothing is deleted |
| `clean [ids…]` | Clean now: every cleaner that is on, or the ones named (`xcode homebrew`) |
| `stop` | Stop the running clean after its current step |

`--json` prints one JSON result for scripts and coding agents (also when the command fails:
`{"ok": false, "exitCode": 1, "error": {"code": "notRunning", "message": "…"}}`), `-v` adds each
cleaner's output. `status`, `free`, `list` and `last` give up after 30 s if the app does not answer. For
`clean`, busy cleaners are skipped and reported (`--skip-busy`, the default), waited for
(`--wait N` seconds) or cleaned anyway (`--force`); OrbStack's full reset also needs
`--force-orbstack-reset`. Exit codes: `0` done, `1` error, `2` usage, `3` nothing ran because something
was busy, `4` a rule of the app held it back.

The command asks the running app, over a socket only your user can open, so the app's rules apply:
the first clean waits for a preview seen **in the app**, cleaners that are off stay off, and a command
of your own runs only after you ran it by hand in the app. Requests name cleaners by id only, never a
path or a command. `status`, `free`, `list` and `last` also work while the app is not running; `clean`
and `preview` open it.

**Shortcuts.** The Shortcuts app has Clean Now, Preview Clean, Get Free Space and Get Last Clean, also
in Spotlight and Siri ("Clean my Mac with CleanMyMini"). They follow the same rules as the command.

## Updates

At launch and once a day (Settings › Updates; on by default, and Check Now), the app asks GitHub for
the latest release of this repository: one request with the app's name and version, nothing about you
or your Mac. A newer version opens a window of its own with its notes: Update, Later or Skip This
Version. It comes up when the update is found and again at each launch while it is waiting (never
during a clean or a preview, and never over the welcome or What's new); closing it only puts it
away until the next launch. Meanwhile a small dot on the menu bar icon and a line at the top of the
panel (Update, Later, Details…) say an update is waiting, as do one notification per version and
Settings › Updates. Later hides all of it for a day; Skip This Version for good. Nothing installs
without a click, and never during a clean.

Update downloads the release from GitHub, checks its size and checksum, unpacks it safely, and
installs it only if it is this app, newer, signed with the developer's Developer ID and notarised by
Apple, the root helper and the command included. Then it replaces the app in one step and restarts;
"What's new" shows once. Anything not exactly right deletes the download and offers the release page
instead, as do copies outside Applications and development builds.

## Known limitations

- **Tested on one Mac.** Every version so far has run on one Apple silicon Mac mini with macOS 27.
  macOS 14 and 15, laptops, other desktops and a second user account are still to be tried
  (the list is in [docs/RELEASE-CHECKLIST.md](docs/RELEASE-CHECKLIST.md)), and so is the root
  helper registering on another Mac.
- **Intel.** The app is universal, but its Intel half has never run: no Intel Mac has tried it yet.
- **Homebrew.** The cask lives in hetGE's own tap (`hetge/tap/cleanmymini`), not in Homebrew's main
  list yet.
- **Mole.** How the app keeps the Trash and your keep list out of Mole's runs mirrors Mole 1.78's
  whitelist rules. A later Mole that reads its whitelist differently could clean something the app
  meant it to keep; Mole's own changelog is worth a look before updating it.
- **System Integrity Protection.** On a Mac with SIP on (the usual case), macOS does not let anyone,
  the root helper included, remove Apple AI's system model bundles. They are left alone, reported as
  protected and not counted. Files macOS protects in the System leftovers folders are counted the
  same way. Only the user's own Apple AI history and caches are cleaned there.
- **System leftovers.** It is tested on this Mac's own folders with the user part read-only and the
  system folders on test copies; the root helper's part has not removed real system files yet. The
  "in use" check sees only the processes your user can see (`lsof`).
- **Larger text.** The panel and windows use fixed text sizes: macOS's larger text setting does not
  reach apps like this one. A Settings pane that outgrows its window scrolls instead of being cut off.
- **VoiceOver** reads an empty row between the groups of the Settings sidebar (a quirk of the macOS
  sidebar list).
- **English only.**

## Uninstall

1. In Settings › Permissions turn off the root helper, and in Settings › General remove the command
   line tool if you installed it.
2. Turn off Launch at login.
3. Quit the app and delete `/Applications/CleanMyMini.app`.
4. Optionally: `rm -rf ~/Library/Application\ Support/CleanMyMini` and
   `defaults delete com.hetge.CleanMyMini`.

## More

- [CHANGELOG.md](CHANGELOG.md): what changed in each version.
- [PRIVACY.md](PRIVACY.md): what the app keeps on your Mac and its one network request.
- [SECURITY.md](SECURITY.md): how to report a vulnerability.
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md): building, tests, dry-run flags, file locations, releasing,
  and how the animated icons above are made.

## Licence

© 2026 hetGE. All rights reserved: the source is here to read, not licensed for reuse. See [LICENSE](LICENSE).
