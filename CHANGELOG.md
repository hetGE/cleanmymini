# Changelog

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
