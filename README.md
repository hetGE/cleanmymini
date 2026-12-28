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

When free space stays under a threshold (5 GB by default), CleanMyMini runs its cleaners one after
another and shows each step as it happens; if you like, it also cleans weekly or monthly on a
schedule. If a cleaner's target looks busy — running containers, a
package install, a build, possibly started by a coding agent — it asks before touching anything.

Nothing goes before you have looked: on a new install the first clean shows a preview of what each
cleaner would remove, with sizes, and automatic cleaning waits until you have seen one.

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

With Reduce Motion on, the icon shows still pictures instead of animations.

## In action

<p align="center">
  <img src="docs/images/welcome.png" width="520" alt="The welcome window, Found on this Mac: chips for Xcode, Homebrew, pnpm, npm, OrbStack, Docker Desktop and Mole, and a switch for each cleaner"><br>
  First run: a short welcome finds what is on your Mac, switches on the cleaners that fit, asks for permissions, and ends with a preview.
</p>

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/images/popover-light.png" width="340" alt="The menu bar panel in light mode, listing the cleaners with their estimates; Xcode and Homebrew say Mole handles this; below them a small chart of free space over eight weeks with a dot for each clean, and the total freed"><br>Click the icon: free space, what each cleaner could win back, and eight weeks of free space at a glance.</td>
    <td align="center" width="50%"><img src="docs/images/popover-dark.png" width="340" alt="The menu bar panel in dark mode, with the free-space chart and the next scheduled clean in its footer"><br>The same panel after dark. The footer says when the next scheduled clean is.</td>
  </tr>
</table>

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/images/cleaning.png" width="340" alt="The panel during a clean: step 2 of 8 running, with live output"><br>Mid-clean: one step at a time, live output, and how much has been freed so far.</td>
    <td align="center" width="50%"><img src="docs/images/ask.png" width="340" alt="The panel asking before cleaning because pnpm and OrbStack are in use"><br>Something looks busy? It asks first: clean everything, skip the busy ones, or not now.</td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/preview.png" width="760" alt="The Cleaning log in preview mode: what each cleaner would free, a total, and a Clean all now button"><br>
  Preview first: what each cleaner would remove, with sizes and a total. Nothing is deleted until you click Clean.
</p>

<p align="center">
  <img src="docs/images/log.png" width="760" alt="The Cleaning log window following every cleaner's output"><br>
  The Cleaning log follows every cleaner's output, for the whole run or one step.
</p>

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-general.png" width="400" alt="Settings, General: launch at login, the welcome, icon, app icon style, show app in"><br>General: pick your Mac, a light or dark app icon, and where the app shows up.</td>
    <td align="center" width="50%"><img src="docs/images/settings-cleaners.png" width="400" alt="Settings, Cleaners: switch each cleaner on or off, and see its script"><br>Cleaners: switch each one on or off, and see what it runs.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-developer.png" width="400" alt="Settings, Developer Tools: Xcode, Homebrew, pnpm, OrbStack and Docker Desktop, with the piles Mole handles"><br>Developer Tools: each tool cleaned with its own commands; what Mole already removes is left to it.</td>
    <td align="center" width="50%"><img src="docs/images/script.png" width="400" alt="The read-only script viewer showing clean_pnpm.sh"><br>Script…: the exact command and the script behind each step, read-only.</td>
  </tr>
  <tr>
    <td align="center" colspan="2"><img src="docs/images/settings-custom.png" width="520" alt="Settings, Your Cleaners: a Gradle cache, Hugging Face models and build logs emptied as folders, two commands, one not yet run by hand, and the safety rules"><br>Your Cleaners: empty a cache folder or run a command of your own, with the safety rules right there.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-orbstack.png" width="400" alt="Settings, OrbStack: the cleaning mode, prune by default"><br>OrbStack: prune by default; a full reset is your choice.</td>
    <td align="center" width="50%"><img src="docs/images/settings-permissions.png" width="400" alt="Settings, Permissions: the root helper and other permissions"><br>Permissions: one row per permission, each with what to do.</td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/images/settings-automatic.png" width="400" alt="Settings, Automatic Cleaning: clean when space runs low, and a weekly schedule on Sundays at 03:00 with the next run"><br>Automatic Cleaning: when space runs low, and on a schedule if you like.</td>
    <td align="center" width="50%"><img src="docs/images/history.png" width="400" alt="Settings, History: the total freed since the first clean, per cleaner, and the latest cleans with what started them"><br>History: everything freed so far, per cleaner, and every clean.</td>
  </tr>
  <tr>
    <td align="center" colspan="2"><img src="docs/images/about.png" width="400" alt="Settings, About, with the total freed"><br>About.</td>
  </tr>
</table>

## What it cleans

Cleaners run in this order. Every step except the first two runs as you.

| Step | What is removed | Needs |
|---|---|---|
| Power log | macOS power log databases | Root helper |
| Apple AI data | Apple Intelligence caches and, optionally, downloaded model bundles | Root helper for model bundles |
| Xcode | Derived data (optionally keeping that of projects changed in the last few days), unavailable simulators (`xcrun simctl delete unavailable`), device support except the two newest OS versions (and any used in the last 90 days), simulator caches while no simulator runs. Archives are never touched | Xcode |
| Homebrew | Old versions and cached downloads (`brew cleanup --prune=all`, or `--prune=N` to keep recent downloads); installed versions are kept | Homebrew |
| pnpm store | The package store and pnpm's caches (`pnpm store prune`, then the store and cache folders; packages are downloaded again when needed), or with "keep the package store" only the prune and the caches | pnpm |
| OrbStack | By default a prune: unused images, stopped containers and the build cache; volumes and Linux machines are kept. A full reset (everything, volumes included) is a choice in Settings, optionally always asking first | OrbStack |
| Docker Desktop | Unused images, stopped containers, unused networks and the build cache (`docker system prune -af`, `docker builder prune -af`), only while Docker Desktop is already running; volumes are never touched | Docker Desktop |
| Trash | Only items that went to the Trash more than 30 days ago (you choose the age). Off until you turn it on | Full Disk Access |
| Your cleaners | What you set up: the items inside a folder you chose, or a command you wrote (see [Your own cleaners](#your-own-cleaners)) | — |
| Mole | Whatever `mo clean` removes; the Trash is left alone by default | [Mole](https://mole.fit) (`brew install mole`) |

Steps whose tool is not installed are left out: the app looks for each tool where it is usually
installed, and Settings shows those cleaners as "Not installed". Each cleaner can be switched off in
Settings, and Preview shows what it would remove on your Mac before it runs.

**One owner per pile.** Mole also clears derived data, old simulators, device support, simulator
caches, Homebrew's cleanup and Docker's build cache. While Mole is installed and on, the app's own
step leaves those to Mole and says "Mole handles this", so nothing is cleaned twice; with Mole off or
missing, the app's step does them. Mole skips derived data and device support while Xcode is open;
when a clean starts with Xcode open, the Xcode step removes those two itself and Mole is told to keep
them for that run, so they still have one owner and still get cleaned.

**Skip small steps.** In Settings > Cleaner Options you can give any cleaner a minimum: in a clean of
several, a cleaner whose estimate is under it is skipped and its row says so ("under 200 MB"). A
cleaner without an estimate runs, and a cleaner you run on its own always runs.

Updating from 0.3 or earlier? The Xcode, Homebrew, Docker Desktop and Trash cleaners start **off**
for you; the panel and Settings mention them once.

> [!WARNING]
> The OrbStack step keeps volumes and Linux machines by default ("Prune — keeps volumes"). If you
> choose **"Full reset — deletes volumes"** or **"Full reset, always confirm"** in Settings > OrbStack,
> a clean deletes all containers, images, build cache, **volumes and machines** — local dev
> databases included. Installs updated from 0.1 keep the mode they had, which was the full reset
> unless you changed it: check Settings > OrbStack, and use Preview to see what is there.

## Features

- **Welcome.** On a new install a four-step welcome looks at what is on the Mac (Xcode, Homebrew,
  pnpm, npm, Bun, Yarn, OrbStack, Docker Desktop, Mole), switches on the cleaners that fit, asks for
  permissions where it explains them, and ends with a preview of what you could free. Every step can
  be skipped; it is in Settings > General > Welcome. Looking is read-only: nothing is opened.
- **Menu bar monitor.** Free space next to a small animated Mac: calm when all is well, worried
  when space is low, sad when it is critical, sweeping while a clean runs, happy when it worked.
  The icon follows your Mac (Mac mini, Mac Studio, MacBook or iMac) or the one you pick.
- **Menu bar, Dock or both.** Settings > General > Show app in: Menu bar only (the default), Dock only
  (the Dock icon opens the app's window), or Menu bar and Dock. The Dock icon has a menu with Clean Now.
- **Light or dark app icon.** The app icon follows the system appearance, or stays light or dark.
- **Automatic cleaning.** Cleans when free space falls under your threshold, with a waiting time
  between cleans and an optional target to stop at.
- **On a schedule.** Optionally also weekly (a day and a time) or monthly (a day from the 1st to the
  28th), whatever the free space (Settings > Automatic Cleaning). A scheduled clean goes through the
  same checks as a low-space one: it asks if a tool is busy, waits for your first preview, leaves out
  commands you have not run by hand, and never runs within the wait after another clean. A time the
  Mac slept through runs once when it is awake again. It runs inside the app: no launch agent.
- **What it has done for you.** A line such as "Freed 190 GB since March 2026" in History and About, with what each
  cleaner freed, from the same measurements History shows (kept when old history is trimmed). The
  panel shows free space over the last eight weeks, with a dot for each clean. Readings are taken
  about once an hour and kept for 90 days in a small file on the Mac; nothing leaves it.
- **Preview.** "What would be removed" for every cleaner or one, with sizes and a total, before
  anything is deleted: the Preview button, or the eye on each row. It ends with a Clean button.
  Read-only: it never quits OrbStack or stops anything, so it also runs while tools are busy.
- **Looks before the first sweep.** On a new install the first clean shows the preview first, and
  automatic cleaning waits until you have seen one (or allow it in Settings > Automatic Cleaning).
- **Asks when it should.** If OrbStack or Docker Desktop has containers running, pnpm or brew is
  installing, or a build is running, you choose: clean everything, skip the busy ones, or not now.
- **Developer tools.** Xcode, Homebrew and Docker Desktop are cleaned with each tool's own commands
  (Settings > Developer Tools), and the Trash cleaner removes only items trashed a while ago.
- **Your own cleaners.** Empty a cache folder or run a command of your own, next to the built-ins:
  in the panel, Preview, the log and History. Share them as a small recipe file; importing one shows
  exactly what it would add first.
- **Options instead of edits.** Keep recent Xcode projects' derived data, keep recent Homebrew
  downloads, keep the pnpm store, give Mole a list of paths to keep, and skip steps that would free
  less than you care about. The built-in scripts stay read-only.
- **Show script.** Settings > Cleaners and Developer Tools > Script… (and the Cleaning log) shows what
  each step runs: the embedded script, how the Trash step decides an item is old, or Mole's fixed
  command and how the Trash is protected. Read-only, with Copy.
- **Live log.** A log window follows every cleaner's output, for the whole run or one step.
- **History.** Every clean is recorded with how much each step freed and what started it (by hand,
  low space, the schedule, the command line or a shortcut).
- **Command line and Shortcuts.** A `cleanmymini` command for scripts and coding agents, and
  Shortcuts actions (Clean Now, Preview Clean, Get Free Space, Get Last Clean), also in Spotlight and
  Siri. Both ask the running app, so the same rules apply; a busy tool is skipped and reported, never
  asked about. See [Command line](#command-line).
- **Stays up to date.** Checks the app's GitHub releases once a day and offers a newer version in
  the panel and Settings > Updates; Update installs it in one click after checking it, then restarts.
  "What's new" shows after an update. See [Updates](#updates).
- **Settings with search.** Thresholds, cleaners, your own cleaners, options, OrbStack mode, Mole
  options, permissions, history and updates, all in one window.

## Requirements

- macOS 14 or later
- Xcode, and an "Apple Development" or "Developer ID Application" signing certificate, to build
- Optional: Xcode, Homebrew, pnpm, OrbStack, Docker Desktop, Mole — each enables its own cleaner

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

1. Open CleanMyMini from `/Applications`. It appears in the menu bar (no Dock icon by default) and
   opens its welcome: what it found, permissions, then a preview of what a clean would remove.
   Automatic cleaning starts after that preview.
2. Anything you skipped is in Settings > Permissions: follow each row. The root helper is approved
   in System Settings > General > Login Items.
3. To check an install from Terminal: `/Applications/CleanMyMini.app/Contents/MacOS/CleanMyMini --print-status`
   prints the version, free space, permissions (including whether the root helper answers),
   what was found and the settings. It only reads.

## Permissions

The power log and the Apple AI model bundles are owned by the system, so those two steps go through
a small signed launch daemon (`CleanMyMiniDaemon`) that the app registers with macOS. It accepts
requests only from the app, only for a fixed list of paths, and can be turned off in
Settings > Permissions. Everything else runs as you. macOS keeps the Trash private: the Trash
cleaner needs Full Disk Access for the app (Settings > Permissions).

## Your own cleaners

Settings > Your Cleaners holds up to 20 cleaners of your own. They run after the built-in cleaners
and before Mole, always as you; the root helper never runs anything you add. Each can be busy while
a process you name runs (then the app asks first, as for the built-ins) and can have a minimum.

**Empty a folder** (the default) removes the items directly inside one folder; the folder itself
stays. Optionally only items not changed for N days (the newest date of anything inside an item
counts) or whose name matches a pattern like `*.log`. It runs inside the app, without a shell. The
folder is checked when you save it and again before every preview and run, on its real path with
links resolved. These are refused, with the reason shown:

- anything outside your home folder, the home folder itself, `/` or another volume, and any folder
  less than two levels inside your home folder (`~/.gradle/caches`, not `~/.gradle`);
- Desktop, Documents, Downloads, Pictures, Movies, Music, Public and Applications, and everything in
  them; sync folders in your home folder (Dropbox, Google Drive, OneDrive, Box);
- `~/Library` itself and its folders, except inside Caches, Logs and Developer (`~/Library/Caches/<app>`)
  and folders named as caches inside Application Support (`Cache`, `CachedData`, `GPUCache`…); never
  Keychains, iCloud Drive (`~/Library/Mobile Documents`) or `~/Library/CloudStorage`;
- the Trash (its own cleaner keeps recent items), `.ssh`, `.gnupg`, `.aws`, `.azure`, `.kube`,
  `.docker`, `.password-store` and other credential folders, Xcode archives and Xcode's UserData;
- a repository (git, Mercurial, Subversion or Jujutsu; bare git repositories too) or a folder inside
  one, unless you tick "This is a build folder" (its `.git` is then still kept); a folder with a
  repository one or two levels down; anything inside a `.git` folder; a mount point;
- a path whose links cannot be resolved safely (too many, too long, or pointing nowhere), and a path
  that starts or ends with a space;
- a folder a built-in cleaner, Mole or another of your cleaners already handles ("already handled by …").

Each item is checked again just before it is removed (still in the same folder, still old enough).
Removing works from the folder opened by its checked real path, never by following a path again:
links are removed as links and never followed, and other volumes are never entered.

**Run a command** runs one command line with `/bin/zsh -f -c`, as you, from your home folder, with
a minimal environment and a time limit, its output in the log. CleanMyMini cannot know what a
command removes: it shows a warning when you add one, Preview only shows the command (or runs a
preview command you supply), and the command is left out of automatic cleaning until you have run it
once by hand and it finished without an error. Changing the command asks for that again.

**Recipes.** Export… saves cleaners as a small `.cleanmymini-recipe` file (JSON) to share. Import…
always shows exactly what a recipe would add, folders and commands in full, before anything is
added. Folders that break a rule are not added; imported commands start switched off and unproven.

## Command line

`cleanmymini` lives inside the app (`CleanMyMini.app/Contents/Helpers/cleanmymini`). Settings >
General > Command line tool > Install… links it into `/usr/local/bin` if you can write there, otherwise
`~/.local/bin` (no administrator password); the sheet says when that folder is not on your PATH and
gives the line to add, or the full path to copy. Remove takes the link away again.

```
$ cleanmymini preview
Power log      about 1.5 GB
Xcode          about 9.4 GB
pnpm store     about 3.8 GB  (busy now: pnpm install is running)
Mole           at least 783 MB
Total          at least 15.5 GB
Nothing was deleted.

$ cleanmymini clean --skip-busy
Talking to CleanMyMini 0.7.0 (build 7, pid 812).
… Power log
  Power log       freed 1.5 GB  (2.6 s)
… Xcode
  Xcode           freed 9.4 GB  (12.3 s)
… Mole
  Mole            freed 783 MB  (41.0 s)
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
| `clean [ids…]` | Clean now: every cleaner that is on, or the ones named (`xcode homebrew` or `xcode,homebrew`) |
| `stop` | Stop the running clean after its current step (a running script is never interrupted) |

Options: `--json` prints one JSON result (handy for scripts and coding agents), `-v` also prints each
cleaner's output, `--no-launch` fails instead of opening the app. For `clean`: `--skip-busy` (the
default) leaves out busy cleaners and reports them, `--wait N` waits up to N seconds for them first,
`--force` cleans them too; OrbStack's full reset (modes Full reset and Confirm first) also needs
`--force-orbstack-reset`.

Exit codes: `0` done, `1` error (the app could not be reached, a cleaner cannot run here, or a step
failed), `2` usage (unknown command, option or cleaner), `3` nothing ran because something was busy,
`4` a rule of the app held it back (no preview seen in the app yet, the cleaner is switched off, a
command of your own not yet run by hand, OrbStack's full reset without its flag).

The command is a thin client: it asks the running app, over a socket in
`~/Library/Application Support/CleanMyMini/control/` that only your user can open, and the app
decides with its own rules. Requests name cleaners by id only; no path or command can be passed.
What it applies:

- the first clean waits until you have looked at a preview **in the app** (or allowed it in
  Settings > Automatic Cleaning); `cleanmymini preview` shows the same list but does not count;
- only cleaners that are on run; a command of your own runs only after you have run it once by hand
  in the app, and a clean from the command line never counts as "by hand";
- minimums, the target and Stop work as in the app; the wait between automatic cleans does not block
  a clean you ask for, and it is not cut short by one either;
- `clean` and `stop` first print which copy of the app they talk to (version, and whether it is a dry run).

`status`, `free`, `list` and `last` also work while the app is not running (they read its files).
`clean` and `preview` open the app if it is not running (`--no-launch` to fail instead); a clean
that has started goes on in the app if the command is interrupted. History records it as
"Command line".

### Shortcuts

The Shortcuts app lists CleanMyMini's actions: **Clean Now** (all cleaners that are on, or chosen
ones; skip busy ones or wait up to 10 minutes for them), **Preview Clean** (returns the list as text
and the total in bytes), **Get Free Space** (a size) and **Get Last Clean**. "Clean my Mac with
CleanMyMini", "Preview a clean in CleanMyMini" and "Free space in CleanMyMini" work in Spotlight and
with Siri. They run inside the app, by the same rules as the command; History says "Shortcut".

## Updates

At launch and once a day (Settings > Updates > Check for updates automatically, on by default; or
Check Now), the app asks GitHub for the latest release of this repository.

- **What is sent.** One plain `GET https://api.github.com/repos/hetGE/cleanmymini/releases/latest`
  with the headers `User-Agent: CleanMyMini/<version>`, `Accept: application/vnd.github+json`,
  `X-GitHub-Api-Version` and `Accept-Language: en` (and the ETag of the previous answer, so an
  unchanged answer costs nothing). No identifiers, no cookies, no account, nothing about the Mac or
  its disk. Failures back off (1, 2, 4… hours, at most a day) and GitHub's rate limits are respected.
  While the repository's releases are not public, GitHub answers "not found" and the app says nothing.
- **What it offers.** A newer release (not drafts or pre-releases) shows a calm line in the panel and
  its notes in Settings > Updates, with Update, Later and Skip This Version, and one notification per
  version. Nothing installs without a click, and never while a clean, a preview or a question is open.
- **How an update is verified.** Update downloads `CleanMyMini-<version>.zip` and its `.sha256` over
  HTTPS from this repository's releases on GitHub only, checks the size and the checksum, refuses an
  archive with anything outside `CleanMyMini.app` (absolute paths, `..`, symbolic links), unpacks it
  next to the installed app, and installs it only if it is `com.hetge.CleanMyMini`, the offered
  version and newer than the running one, its signature is valid (deep, strict) and comes from the
  developer's Developer ID (team 7T4C477WWF), it is notarised by Apple (and accepted by Gatekeeper),
  and the root helper and the `cleanmymini` command inside carry the same signature. Then the new copy
  replaces the old one in one step (the old one is put back if anything fails) and the app restarts.
- **When it opens the release page instead.** Any check failing (the download is deleted and the panel
  says it could not be verified), a copy that is not in `/Applications` or `~/Applications`, one that
  macOS runs from a temporary location or a read-only disk, and development builds.
- **After an update** "What's new" shows the new version's changes once, and the root helper is checked
  (if macOS asks to approve it again, Settings > Permissions says so).

## Mole

Mole is a third-party tool and is not bundled; CleanMyMini runs the copy you installed. Mole
normally empties the Trash. With "Leave the Trash alone" on (the default), the app adds `~/.Trash`
to Mole's whitelist for the duration of each run and removes exactly that entry afterwards. Mole's
`clean` command has no option that is safe to add, so Settings > Mole offers a keep list instead:
paths added to the whitelist the same way, for each run only. A path there can only make Mole remove
less.

## Uninstall

1. In Settings > Permissions, turn off the root helper; in Settings > General, remove the command
   line tool if you installed it.
2. Turn off Launch at login.
3. Quit the app and delete `/Applications/CleanMyMini.app`.
4. Optionally: `rm -rf ~/Library/Application\ Support/CleanMyMini` and
   `defaults delete com.hetge.CleanMyMini`.

## Development

Building, tests, dry-run flags and file locations are in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md),
including how to regenerate the animated icons above.

## Status

Private pre-release. Release builds are made with `tools/release.sh` (see
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#releasing)); they are signed with Developer ID and notarised
through the Apple account in Xcode.

## License

© 2026 hetGE. All rights reserved.
