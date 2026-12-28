# Changelog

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
