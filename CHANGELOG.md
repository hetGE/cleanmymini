# Changelog

## 1.1.2 (build 14) — Windows that come forward

- Settings, the cleaning log, Review and the other windows now always come to the front when you
  open them, also right after a clean or after opening and closing another window, from a
  minimised window, from another Space or over an app in full screen.
- After an update, CleanMyMini now visibly comes back: What's New opens in front of your other
  windows, and the app is started again if the first try did not take.

## 1.1.1 (build 13) — Updates you can see

- A newer version now opens its own window, with its notes and Update, Later and Skip This Version.
  It comes up once when the update is found and again at each launch until you update, skip it or
  choose Later, and never during a clean or a preview.
- A small dot on the menu bar icon says an update is waiting; it goes away once you update, skip it
  or choose Later.
- The update line is now at the top of the panel, with buttons to update, put it off or see the
  details, and clicking the update notification opens the update window.

## 1.1.0 (build 12) — System leftovers

- New cleaner, System leftovers: stale temporary, diagnostic, log and cache items. It clears old
  copies Finder leaves in your temporary folder (often several GB), other stale items there, and
  the temporary folders of simulators that no longer exist.
- With the root helper it also clears old crash and diagnostic reports, rotated system logs,
  temporary cache files and core dumps from the system folders a normal clean cannot reach.
- An item counts as stale only when it was neither changed nor created in the time you choose:
  1 day, 1 week (the default) or 1 month (Settings › Cleaner Options). Anything in use, lock
  files, sockets and databases are left alone, and the preview lists every place first.
- Optionally trims old archives of the system log as well (off by default).
- Clearer report and honest estimate when macOS protects Apple AI model bundles: one line per
  reason, and bundles that cannot be removed on this Mac are no longer counted.

## 1.0.0 (build 11) — First release

- A menu bar app that watches free space and, when it runs low, clears caches and leftovers you can
  safely lose. A small Mac in the menu bar shows how the disk is doing.
- Preview first: see what each cleaner would remove, with sizes, before anything is deleted. The
  first clean is always a preview, and it asks before touching a tool that is busy.
- A short welcome looks at what is on this Mac, shows the cleaners that fit with a switch for each,
  explains the permissions it asks for and ends with a preview. Every step can be skipped.
- Cleaners for the power log, Apple AI data, the pnpm store, OrbStack, Mole, Xcode, Homebrew,
  Docker Desktop and old Trash items, each cleaned by one step with the tool's own commands. Add
  cleaners of your own for a folder or a command.
- Cleans on a schedule if you like, and keeps a history with totals of what was freed.
- A `cleanmymini` command and Shortcuts actions, verified one-click updates, and a universal app
  for Apple silicon and Intel Macs running macOS 14 or later.
