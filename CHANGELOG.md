# Changelog

**From 0.1 to 1.0.** 0.1 was a menu bar monitor that cleaned five things when free space ran low.
On the way to 1.0 it learned to show a preview before anything is deleted (0.2), to look at what is
on the Mac when it first opens (0.3), to clean Xcode, Homebrew, Docker Desktop and old Trash items
with one owner per pile (0.4), to take cleaners and options of your own (0.5), to clean on a schedule
and keep totals (0.6), to answer a `cleanmymini` command and Shortcuts (0.7), and to update itself
from verified downloads (0.8). 0.9 and 1.0 added no features: they went over what deletes, what is
stored and what is said, once more.

## 1.0.0 (build 10) — Ready

- Version 1.0: the same app as 0.9, looked over once more, with the small fixes below. No new
  features.
- If CleanMyMini quit during a Mole run, the lines it had added to Mole's whitelist are now taken out
  at the next launch, not only before the next Mole run. Only its own marked lines, and never while
  Mole is running.
- `cleanmymini --json` also prints a JSON error when the command itself fails (app not running,
  wrong option, no answer); exit codes are unchanged. `status`, `free`, `list` and `last` give up
  after 30 seconds instead of waiting for an app that stopped answering.
- Keyboard and VoiceOver: ↑ and ↓ move through the steps in the Cleaning log after a click on one,
  and VoiceOver starts each welcome step at its heading.
- Small wording fixes.

## 0.9.0 (build 9) — Dress rehearsal

- No new features: a release of fixes and polish before 1.0, after a review of everything that
  deletes, the cleaning rules, stored data, the command line and the updater.
- Sizes are counted as Finder and About This Mac count them (1 GB = 1,000,000,000 bytes) everywhere:
  the panel, Settings, the log, `cleanmymini` and Shortcuts now agree ("245 GB", not "228 GB" in one
  place and "245.1 GB" in another). Thresholds follow, so 5 GB now means a little less than before.
- Safer deleting: the Trash cleaner never follows a Trash folder that is a link; OrbStack's prune
  always talks to OrbStack's own engine, never to Docker Desktop's; Mole's keep list refuses paths
  Mole would silently ignore; the root helper stops only processes holding the power log itself;
  the update unpacker refuses an archive whose contents differ from what it announces.
- Steadier: settings that cannot be read no longer turn on cleaners you had off, a full disk no
  longer loses a saved setting or a clean's history line, and one damaged reading no longer empties
  the free-space chart. Fixed races between estimates and a clean, a question left open blocking
  automatic cleaning (it now counts as Not now after an hour), a clock set back stopping cleaning,
  an update restarting during a clean, and `cleanmymini clean --wait` going on after Ctrl-C.
- Universal: runs on Intel Macs too (not yet tested on one). Accessibility labels and keyboard use
  reviewed; an app updated from an earlier version is never shown the welcome unasked.
- A privacy note (PRIVACY.md), security policy, licence notice, issue templates and a Homebrew cask
  ready for the public release.

## 0.8.0 (build 8) — Stays fresh

- Checks GitHub for a newer release at launch and once a day (Settings › Updates; on by default,
  with Check Now). The check sends only the app's name and version; until the releases are public
  it quietly finds nothing.
- A newer version shows a calm line in the panel and in Settings › Updates with its notes: Update,
  Later or Skip This Version, and one notification per version. Nothing installs without a click,
  and never during a clean or preview.
- Update downloads the release from GitHub, checks its size and checksum, unpacks it safely, and
  installs it only if it is this app, newer, signed with the developer's Developer ID and notarised
  by Apple (the root helper and the command too). Then it replaces the app in place and restarts it.
- Anything not exactly right deletes the download and offers the release page instead, as do copies
  outside Applications and development builds.
- After an update, "What's new" shows this list once (also in Settings › Updates), and the root helper
  is checked and re-registered if needed.

## 0.7.0 (build 7) — Remote control

- A `cleanmymini` command inside the app (Settings › General › Command line tool links it into
  `/usr/local/bin` or `~/.local/bin`, no password): `status`, `free`, `list`, `last`, `preview`,
  `clean`, `stop`, with `--json` and exit codes for scripts and coding agents.
- It asks the running app to act, over a socket only you can reach, so the app's rules apply: the
  first clean waits for a preview seen in the app, cleaners switched off stay off, and a command of
  your own runs only after you ran it by hand in the app.
- From outside, a busy tool never opens a question: it is skipped and reported (default), waited for
  (`--wait N`), or cleaned with `--force`. OrbStack's full reset needs `--force-orbstack-reset`.
- Shortcuts actions: Clean Now, Preview Clean, Get Free Space and Get Last Clean, also in Spotlight
  and Siri ("Clean my Mac with CleanMyMini"). They take the same path as the command.
- History says "Command line" or "Shortcut" for those cleans. A version before 0.7 skips such
  history lines (everything else still loads).

## 0.6.0 (build 6) — A steady rhythm

- Clean on a schedule (Settings › Automatic Cleaning): off by default; weekly on a day and time, or
  monthly on a day from the 1st to the 28th. It runs inside the app's own timer, through the same
  path as a low-space clean: busy tools make it ask and wait, it waits for the first preview, leaves
  out commands not yet run by hand, applies minimums, and never runs within the wait after another clean.
- A time missed while the Mac slept or was off runs once at the next chance, not once per missed
  time. Clock changes are handled: daylight saving (a skipped time runs at the next one that exists,
  a repeated time once) and a clock set back.
- Totals: "Freed 190 GB since March 2026" in History and About, with what each cleaner freed. Kept in
  a small totals file next to the history, built from it on the first launch, so they survive the
  history's 500-clean limit.
- Free space over the last eight weeks in the panel, a dot for each clean (VoiceOver reads the lowest
  and current figures). Sampled about once an hour into a local file kept for 90 days.
- History says what started each clean: Manual, Low space or Scheduled. The panel's footer shows the
  next scheduled clean, and `--print-status` the schedule, its next run and the totals.

## 0.5.0 (build 5) — Make it yours

- Your own cleaners (Settings › Your Cleaners, up to 20): empty a folder, optionally only items
  not changed for N days or matching a name pattern, or run a command. They appear in the panel,
  Preview, the Cleaning log, History, the welcome and `--print-status` like the built-ins, run after
  them and before Mole, always as you and never through the root helper.
- Folders are checked when saved and again before every run, on the real path: only inside your
  home folder and two levels down, never personal folders, ~/Library itself (only its Caches, Logs
  and Developer folders), iCloud Drive, the Trash, key folders, git working trees, or what another
  cleaner already handles. Links are removed as links, never followed. A command shows a warning,
  cannot be previewed, and joins automatic cleaning only after you have run it once by hand.
- Recipes: export cleaners as a small `.cleanmymini-recipe` file and import them; an import always
  shows exactly what it would add first, and imported commands start off and unproven.
- Options instead of edits (Settings › Cleaner Options): Xcode keeps the derived data of recent
  projects, Homebrew keeps recent downloads (`--prune=N`), pnpm can keep its package store; Mole gets
  a keep list added to its whitelist for each run. Minimums skip a step whose estimate is under what
  you care about; the panel says "under 200 MB".
- With Xcode open, Mole skips derived data and device support. The Xcode step now takes them in that
  clean and Mole is told to keep them, so they still have exactly one owner. The panel's Full Disk
  Access notice names the Trash cleaner too, and the Settings window is a little taller.

## 0.4.0 (build 4) — More dust to find

- New cleaners, each with a preview, a busy check and Show script, running as you with the tool's own
  commands: Xcode (derived data, unavailable simulators, old device support, simulator caches; never
  Archives), Homebrew (`brew cleanup --prune=all`) and Docker Desktop (unused images and build cache,
  only while it already runs; never volumes). They appear only when their tool is installed.
- Trash: removes only items that went to the Trash more than 30 days ago (you choose the age). Off by
  default; needs Full Disk Access.
- One owner per pile: while Mole is on, the app leaves to Mole what Mole already removes (derived
  data, simulators, device support, Homebrew's cleanup, Docker's build cache) and says "Mole handles
  this", so nothing is cleaned twice.
- Updating from 0.3 or earlier: the new cleaners start off, and the panel and Settings mention them
  once. New installs get them on for the tools found (the Trash stays opt-in).
- Settings has a Developer Tools pane, the Trash age sits under Cleaners, and with many cleaners the
  panel switches to one-line rows. Cleaners are now described by a registry (groundwork for 0.5).

## 0.3.0 (build 3) — Hello, Mac

- Welcome: on a new install a short four-step welcome looks at what is on the Mac, switches on the
  cleaners that fit, asks for permissions where it explains them, and ends with a preview of what
  you could free. Every step can be skipped; Settings › General › Welcome opens it again.
- Detection: Xcode, Homebrew, pnpm, npm, Bun, Yarn, OrbStack, Docker Desktop and Mole are found from
  their apps, commands and data folders. It only looks: nothing is opened or run.
- Settings follow detection: pnpm, OrbStack and Mole show "Not installed" when their tool is missing,
  instead of a switch that could do nothing. Installs that have cleaned before see no welcome.
- `CleanMyMini --print-status` prints the version, free space, permissions (including whether the
  root helper answers), what was found and the settings, and exits. It only reads.

## 0.2.0 (build 2) — Look before you sweep

- Preview: see what a clean would remove, cleaner by cleaner, with sizes and a total, before
  anything is deleted. From the panel (Preview, or the eye on each row) and from Settings ›
  Automatic Cleaning. It streams into the Cleaning log in a labelled preview mode and ends
  with a Clean button.
- On a new install the first clean shows the preview first, and automatic cleaning waits until
  a preview was seen or you allow it. Installs that have cleaned before are not affected.
- OrbStack's default is now prune: volumes and Linux machines are kept. A full reset is a choice
  in Settings › OrbStack. Settings saved by 0.1 keep their OrbStack mode, and a 0.1 install that
  never changed it keeps the full reset.
- Show script: a read-only view of what each step runs (the embedded script, or Mole's fixed
  command and how the Trash is protected), from Settings › Cleaners and the Cleaning log.
- The scripts' `--dry-run` modes list what would go with sizes and never start, stop or quit
  anything; the power log and Apple AI scripts gained the same careful preview.

## 0.1.0 (build 1)

- First release: menu bar monitor with the animated Mac, automatic and manual cleaning of the
  power log, Apple AI data, pnpm store, OrbStack and Mole, the Cleaning log, history, and
  Settings with search.
