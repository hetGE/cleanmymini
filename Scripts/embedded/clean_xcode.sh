#!/usr/bin/env bash
#
# clean_xcode.sh - reclaim disk space used by Xcode's regenerable data.
#
# Removes only what Xcode rebuilds or downloads again by itself:
#   derived-data            ~/Library/Developer/Xcode/DerivedData/*  (build products,
#                           indexes; the next build and index are slower once)
#   unavailable-simulators  `xcrun simctl delete unavailable`: simulators whose
#                           runtime is no longer installed (they cannot boot)
#   device-support          old ~/Library/Developer/Xcode/<platform> DeviceSupport
#                           folders (symbols copied from a device). Rule, per
#                           platform folder: the two newest OS versions are kept,
#                           and so is any folder used in the last 90 days; the rest
#                           is removed. Xcode copies them again from a device.
#   simulator-caches        ~/Library/Developer/CoreSimulator/Caches/* (dyld caches
#                           rebuilt on the next simulator boot); skipped while a
#                           simulator or Simulator.app runs
#
# NEVER touched: Archives (your shipped builds and their dSYMs), Products, available
# simulators and their data, UserData, anything outside ~/Library/Developer.
#
# --keep-derived-days N keeps the derived data of every project with anything changed in
# the last N days (its folder, looked at three levels deep); older projects' go.
#
# --skip <pile> leaves one of the piles above alone (the app passes the piles Mole
# removes in the same clean). --dry-run is a read-only preview: it lists each pile
# with sizes and ends with one line
#   Would free: about 3.5 GB (3670016 KB)
# It only reads (du, stat, `xcrun simctl list`), and runs while Xcode builds.
#
# sudo is NOT required: everything here belongs to your user.
#
# Usage: ./clean_xcode.sh [-y|--yes] [-n|--dry-run] [--skip <pile>]... [--keep-derived-days N] [-h|--help]

set -euo pipefail

ASSUME_YES=0
DRY_RUN=0
SKIP=" "
KEEP_VERSIONS=2
KEEP_DAYS=90
KEEP_DERIVED_DAYS=0

usage() {
  cat <<'EOF'
Usage: clean_xcode.sh [options]

Remove Xcode's derived data, unavailable simulators, old device support and
simulator caches. Archives are never touched.

Options:
  -y, --yes            Skip the confirmation prompt
  -n, --dry-run        Preview: list what would be removed, with sizes; change nothing
      --skip <pile>    Leave a pile alone: derived-data, unavailable-simulators,
                       device-support, simulator-caches (repeatable)
      --keep-derived-days N
                       Keep the derived data of projects changed in the last N days
  -h, --help           Show this help
EOF
}

while (( $# )); do
  case "$1" in
    -y|--yes)     ASSUME_YES=1 ;;
    -n|--dry-run) DRY_RUN=1 ;;
    --skip)       shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; SKIP+="$1 " ;;
    --keep-derived-days) shift; [[ "${1:-}" =~ ^[0-9]{1,4}$ ]] || { usage >&2; exit 2; }; KEEP_DERIVED_DAYS=$(( 10#$1 )) ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ $EUID -eq 0 ]]; then
  echo "Do not run this script as root. Run it as the user who owns the Xcode data." >&2
  exit 1
fi

DEV="$HOME/Library/Developer"
DERIVED="$DEV/Xcode/DerivedData"
SIM_CACHES="$DEV/CoreSimulator/Caches"
SIM_DEVICES="$DEV/CoreSimulator/Devices"

skipped() { [[ "$SKIP" == *" $1 "* ]]; }

# Sizes in decimal units, as Finder and the app show them (KB here are 1024 bytes, as du counts).
human() { awk -v kb="$1" 'BEGIN { b = kb * 1024; if (b >= 1e9) printf "%.1f GB", b / 1e9; else printf "%.1f MB", b / 1e6 }'; }
# du exits 1 on an unreadable entry but still prints the total; never let that end the script.
path_kb() { [[ -e "$1" ]] || { echo 0; return; }; { du -sk "$1" 2>/dev/null || true; } | awk '{ kb = $1 } END { print kb + 0 }'; }
children_kb() {
  local dir="$1" total=0 p
  [[ -d "$dir" ]] || { echo 0; return; }
  shopt -s nullglob dotglob
  for p in "$dir"/*; do total=$(( total + $(path_kb "$p") )); done
  shopt -u nullglob dotglob
  echo "$total"
}

# Only paths inside ~/Library/Developer, never Archives.
guard() {
  case "$1" in
    "$DEV"/Xcode/Archives|"$DEV"/Xcode/Archives/*) echo "Refusing to touch Archives: $1" >&2; exit 1 ;;
    "$DEV"/*) ;;
    *) echo "Refusing to touch unexpected path: $1" >&2; exit 1 ;;
  esac
}

remove_children() {
  local dir="$1" p
  [[ -d "$dir" ]] || return 0
  guard "$dir"
  shopt -s nullglob dotglob
  for p in "$dir"/*; do guard "$p"; rm -rf -- "$p" || echo "    could not remove $p"; done
  shopt -u nullglob dotglob
}

XCRUN="$(command -v xcrun || true)"
# xcode-select may point at the Command Line Tools, which have no simctl: then use Xcode itself.
if [[ -n "$XCRUN" ]] && ! "$XCRUN" --find simctl >/dev/null 2>&1; then
  for x in /Applications/Xcode.app /Applications/Xcode-beta.app "$HOME/Applications/Xcode.app"; do
    if [[ -x "$x/Contents/Developer/usr/bin/simctl" ]]; then export DEVELOPER_DIR="$x/Contents/Developer"; break; fi
  done
fi
simctl_ok() { [[ -n "$XCRUN" ]] && "$XCRUN" --find simctl >/dev/null 2>&1; }

# UDIDs of unavailable simulators, one per line (read-only).
unavailable_udids() {
  simctl_ok || return 0
  { "$XCRUN" simctl list devices unavailable 2>/dev/null || true; } |
    sed -n 's/.*(\([0-9A-F]\{8\}-[0-9A-F]\{4\}-[0-9A-F]\{4\}-[0-9A-F]\{4\}-[0-9A-F]\{12\}\)).*/\1/p'
}
unavailable_lines() {
  simctl_ok || return 0
  { "$XCRUN" simctl list devices unavailable 2>/dev/null || true; } | grep -E '\([0-9A-F-]{36}\)' || true
}

simulator_running() {
  pgrep -xq Simulator && return 0
  pgrep -q launchd_sim && return 0
  return 1
}

# Old device support folders, one path per line. Folder names look like
# "17.4 (21E219)" or "iPhone15,2 17.4 (21E219)". Per platform folder: the newest
# KEEP_VERSIONS distinct OS versions stay, and any folder changed in the last KEEP_DAYS.
old_device_support() {
  local ds now cutoff
  now=$(date +%s); cutoff=$(( now - KEEP_DAYS * 86400 ))
  shopt -s nullglob
  for ds in "$DEV"/Xcode/*" DeviceSupport"; do
    [[ -d "$ds" ]] || continue
    local entries=("$ds"/*/)
    (( ${#entries[@]} )) || continue
    # "<version>\t<mtime>\t<path>" for each entry whose name holds a version.
    local table="" e name ver mtime
    for e in "${entries[@]}"; do
      e="${e%/}"; name="${e##*/}"
      ver=$(printf '%s\n' "$name" | grep -oE '(^| )[0-9]+(\.[0-9]+)+( |$)' | head -1 | tr -d ' ' || true)
      [[ -n "$ver" ]] || continue
      mtime=$(stat -f %m "$e" 2>/dev/null || echo "$now")
      table+="$ver"$'\t'"$mtime"$'\t'"$e"$'\n'
    done
    [[ -n "$table" ]] || continue
    local keep
    keep=$(printf '%s' "$table" | cut -f1 | sort -t. -k1,1nr -k2,2nr -k3,3nr -u | head -n "$KEEP_VERSIONS" | tr '\n' ' ')
    printf '%s' "$table" | while IFS=$'\t' read -r ver mtime e; do
      [[ " $keep " == *" $ver "* ]] && continue
      (( mtime >= cutoff )) && continue
      printf '%s\n' "$e"
    done
  done
  shopt -u nullglob
}

# The derived data folders a run removes, one per line: all of them, or with
# --keep-derived-days those of projects with nothing changed in the last N days.
derived_targets() {
  local p
  [[ -d "$DERIVED" ]] || return 0
  shopt -s nullglob dotglob
  for p in "$DERIVED"/*; do
    if (( KEEP_DERIVED_DAYS > 0 )) && [[ -d "$p" && ! -L "$p" ]] &&
       [[ -n "$(find "$p" -maxdepth 3 -mtime -"$KEEP_DERIVED_DAYS" -print -quit 2>/dev/null || true)" ]]; then
      continue
    fi
    printf '%s\n' "$p"
  done
  shopt -u nullglob dotglob
}

# --- gather -------------------------------------------------------------------
TOTAL_KB=0
echo "Xcode: $DEV"

DERIVED_KB=0
DERIVED_LIST=""
if skipped derived-data; then
  echo "Derived data: Mole handles this."
else
  DERIVED_LIST=$(derived_targets)
  if [[ -n "$DERIVED_LIST" ]]; then
    while IFS= read -r p; do DERIVED_KB=$(( DERIVED_KB + $(path_kb "$p") )); done <<< "$DERIVED_LIST"
  fi
  if (( KEEP_DERIVED_DAYS > 0 )); then
    n_all=0; n_go=0
    shopt -s nullglob dotglob; for p in "$DERIVED"/*; do n_all=$(( n_all + 1 )); done; shopt -u nullglob dotglob
    [[ -n "$DERIVED_LIST" ]] && n_go=$(printf '%s\n' "$DERIVED_LIST" | wc -l | tr -d ' ')
    echo "Derived data: $(human "$DERIVED_KB")  (~/Library/Developer/Xcode/DerivedData; keeps $(( n_all - n_go )) project(s) changed in the last $KEEP_DERIVED_DAYS days)"
  else
    echo "Derived data: $(human "$DERIVED_KB")  (~/Library/Developer/Xcode/DerivedData)"
  fi
  TOTAL_KB=$(( TOTAL_KB + DERIVED_KB ))
fi

UNAVAILABLE=""
UNAV_KB=0
if skipped unavailable-simulators; then
  echo "Unavailable simulators: Mole handles this."
elif ! simctl_ok; then
  echo "Unavailable simulators: xcrun simctl is not available (Command Line Tools only?), skipped."
else
  UNAVAILABLE=$(unavailable_udids)
  n=0
  for u in $UNAVAILABLE; do UNAV_KB=$(( UNAV_KB + $(path_kb "$SIM_DEVICES/$u") )); n=$(( n + 1 )); done
  echo "Unavailable simulators: $n, $(human "$UNAV_KB")"
  (( DRY_RUN )) && unavailable_lines | head -12 | sed 's/^ */    /'
  TOTAL_KB=$(( TOTAL_KB + UNAV_KB ))
fi

OLD_DS=""
DS_KB=0
if skipped device-support; then
  echo "Old device support: Mole handles this."
else
  OLD_DS=$(old_device_support)
  if [[ -n "$OLD_DS" ]]; then
    while IFS= read -r p; do DS_KB=$(( DS_KB + $(path_kb "$p") )); done <<< "$OLD_DS"
  fi
  echo "Old device support: $(human "$DS_KB") (keeps the $KEEP_VERSIONS newest OS versions and any used in the last $KEEP_DAYS days)"
  if (( DRY_RUN )) && [[ -n "$OLD_DS" ]]; then
    while IFS= read -r p; do printf '    %10s  %s\n' "$(human "$(path_kb "$p")")" "${p#"$DEV"/Xcode/}"; done <<< "$OLD_DS"
  fi
  TOTAL_KB=$(( TOTAL_KB + DS_KB ))
fi

CACHES_KB=0
SIM_RUNNING=0
simulator_running && SIM_RUNNING=1
if skipped simulator-caches; then
  echo "Simulator caches: Mole handles this."
else
  CACHES_KB=$(children_kb "$SIM_CACHES")
  if (( SIM_RUNNING )); then
    echo "Simulator caches: $(human "$CACHES_KB"), kept while a simulator runs."
    CACHES_KB=0
  else
    echo "Simulator caches: $(human "$CACHES_KB")  (~/Library/Developer/CoreSimulator/Caches)"
  fi
  TOTAL_KB=$(( TOTAL_KB + CACHES_KB ))
fi
echo "Archives are never touched."

# --- preview (--dry-run): read-only --------------------------------------------
if (( DRY_RUN )); then
  echo
  if (( TOTAL_KB == 0 )) && [[ -z "$UNAVAILABLE" ]]; then
    echo "Nothing to remove."
  else
    echo "A clean would run:"
    if (( DERIVED_KB > 0 )); then
      if (( KEEP_DERIVED_DAYS > 0 )); then echo "  rm -rf <the derived data of projects not changed in the last $KEEP_DERIVED_DAYS days>"
      else echo "  rm -rf ~/Library/Developer/Xcode/DerivedData/*"; fi
    fi
    [[ -n "$UNAVAILABLE" ]] && echo "  xcrun simctl delete unavailable"
    [[ -n "$OLD_DS" ]] && echo "  rm -rf <the old device support folders above>"
    (( CACHES_KB > 0 )) && echo "  rm -rf ~/Library/Developer/CoreSimulator/Caches/*"
  fi
  echo "Would free: about $(human "$TOTAL_KB") ($TOTAL_KB KB)"
  exit 0
fi

# --- clean ---------------------------------------------------------------------
if (( ! ASSUME_YES )); then
  read -r -p "Remove $(human "$TOTAL_KB") of Xcode data? [y/N] " reply
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]] || { echo "Aborted."; exit 1; }
fi

FAILED=0
if ! skipped derived-data && [[ -n "$DERIVED_LIST" ]]; then
  echo "==> Removing derived data"
  guard "$DERIVED"
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    guard "$p"
    rm -rf -- "$p" || echo "    could not remove $p"
  done <<< "$DERIVED_LIST"
fi
if ! skipped unavailable-simulators && [[ -n "$UNAVAILABLE" ]]; then
  echo "==> Deleting unavailable simulators (xcrun simctl delete unavailable)"
  "$XCRUN" simctl delete unavailable || { echo "    'simctl delete unavailable' failed"; FAILED=1; }
fi
if ! skipped device-support && [[ -n "$OLD_DS" ]]; then
  echo "==> Removing old device support"
  while IFS= read -r p; do
    guard "$p"
    echo "    ${p#"$DEV"/Xcode/}"
    rm -rf -- "$p" || { echo "    could not remove $p"; FAILED=1; }
  done <<< "$OLD_DS"
fi
if ! skipped simulator-caches && (( CACHES_KB > 0 )); then
  if simulator_running; then
    echo "==> Simulator caches kept: a simulator started meanwhile"
  else
    echo "==> Removing simulator caches"
    remove_children "$SIM_CACHES"
  fi
fi
echo "Done. Xcode rebuilds derived data and caches when it needs them."
exit "$FAILED"
