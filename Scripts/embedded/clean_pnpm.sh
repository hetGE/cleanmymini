#!/usr/bin/env bash
#
# clean_pnpm.sh - reclaim disk space used by the pnpm store and caches.
#
# Default (safe) mode uses pnpm's own CLI:
#   - `pnpm store prune`     removes packages pnpm considers unused (often
#                            little: pnpm keeps most files for future installs)
#   - `pnpm cache delete *`  clears the registry metadata cache
#   - removes the rest of pnpm's cache directory (dlx cache, old cache versions)
# Nothing your projects currently depend on is removed.
#
# With --all the whole content-addressable store is deleted as well. Installed
# projects keep working (node_modules holds its own links/clones of the files),
# but the next `pnpm install` anywhere has to download packages again.
#
# sudo is NOT required: the store belongs to your user. If started with sudo,
# the script drops back to the invoking user so the store is not left with
# root-owned files.
#
# --dry-run is a read-only preview: it lists the store and cache with their
# sizes and what a run would remove, ending with one line
#   Would free: about 3.5 GB (3670016 KB)
# ("at least" without --all, since `pnpm store prune` cannot report ahead what it
# removes). It only reads (pnpm store path, pnpm cache path, du, pgrep) and runs
# even while an install is in progress.
#
# Usage: ./clean_pnpm.sh [-a|--all] [-y|--yes] [-n|--dry-run] [-h|--help]

set -euo pipefail

ALL=0
ASSUME_YES=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: clean_pnpm.sh [options]

Reclaim disk space used by pnpm. By default only unreferenced packages and
caches are removed (via `pnpm store prune` and `pnpm cache delete`).

Options:
  -a, --all       Also delete the entire package store (packages are
                  re-downloaded on the next `pnpm install`)
  -y, --yes       Skip the confirmation prompt
  -n, --dry-run   Preview: list what would be removed, with sizes; change nothing
  -h, --help      Show this help
EOF
}

for arg in "$@"; do
  case "$arg" in
    -a|--all)     ALL=1 ;;
    -y|--yes)     ASSUME_YES=1 ;;
    -n|--dry-run) DRY_RUN=1 ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; usage >&2; exit 2 ;;
  esac
done

# --- privileges -------------------------------------------------------------
if [[ $EUID -eq 0 ]]; then
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    echo "sudo is not needed; re-running as $SUDO_USER..."
    exec sudo -u "$SUDO_USER" -H -- "$0" "$@"
  fi
  echo "Do not run this script as root. Run it as the user who owns the pnpm store." >&2
  exit 1
fi

command -v pnpm >/dev/null || { echo "pnpm not found in PATH." >&2; exit 1; }

# Run pnpm from $HOME so no project's own settings change which store is used.
cd "$HOME"

STORE_DIR="$(pnpm store path)"
CACHE_DIR="$(pnpm cache path)"

# Refuse to touch anything that does not look like a pnpm directory.
guard() {
  case "$1" in
    */pnpm|*/pnpm/*|*/.pnpm-store|*/.pnpm-store/*) ;;
    *) echo "Refusing to touch unexpected path: $1" >&2; exit 1 ;;
  esac
}
guard "$STORE_DIR"
guard "$CACHE_DIR"

# A running install would be corrupted by pruning underneath it. A preview only
# reads, so it goes on and says so.
INSTALL_RUNNING=0
if pgrep -fq '(^|/)pnpm( |$).*(install|add|update|up|i|dlx)( |$)'; then
  INSTALL_RUNNING=1
  if (( ! DRY_RUN )); then
    echo "A pnpm install appears to be running. Wait for it to finish and re-run." >&2
    exit 1
  fi
fi

# --- helpers ----------------------------------------------------------------
run() {
  if (( DRY_RUN )); then
    printf '[dry-run]'; printf ' %q' "$@"; printf '\n'
  else
    "$@"
  fi
}

usage_kb() {
  local total=0 kb p
  for p in "$STORE_DIR" "$CACHE_DIR"; do
    [[ -e "$p" ]] || continue
    kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
    total=$(( total + ${kb:-0} ))
  done
  echo "$total"
}

free_kb() { df -k "$HOME" | awk 'NR==2 {print $4}'; }

# Sizes in decimal units, as Finder and the app show them (KB here are 1024 bytes, as du counts).
human() { awk -v kb="$1" 'BEGIN { b = kb * 1024; if (b >= 1e9) printf "%.1f GB", b / 1e9; else printf "%.1f MB", b / 1e6 }'; }

# du exits 1 on an unreadable entry but still prints the total; never let that end the preview.
dir_kb() { [[ -e "$1" ]] || { echo 0; return; }; { du -sk "$1" 2>/dev/null || true; } | awk '{ kb = $1 } END { print kb + 0 }'; }

# The largest entries directly inside a directory, biggest first (at most 8).
list_entries() {
  local dir="$1" line kb name
  [[ -d "$dir" ]] || return 0
  shopt -s nullglob dotglob
  local entries=("$dir"/*)
  shopt -u nullglob dotglob
  (( ${#entries[@]} )) || return 0
  { du -sk "${entries[@]}" 2>/dev/null || true; } | sort -rn | head -8 | while IFS=$'\t' read -r kb name; do
    printf '    %10s  %s\n' "$(human "$kb")" "${name#"$dir"/}"
  done || true
}

# --- preview (--dry-run): read-only -------------------------------------------
if (( DRY_RUN )); then
  STORE_KB=$(dir_kb "$STORE_DIR")
  CACHE_KB=$(dir_kb "$CACHE_DIR")
  (( INSTALL_RUNNING )) && echo "A pnpm install is running now; a clean would wait for it."
  echo "pnpm store: $STORE_DIR"
  echo "  $(human "$STORE_KB") on disk"
  list_entries "$STORE_DIR"
  echo "pnpm cache: $CACHE_DIR"
  echo "  $(human "$CACHE_KB") on disk"
  list_entries "$CACHE_DIR"
  echo
  echo "A clean would run:"
  echo "  pnpm store prune        (packages no project uses)"
  echo "  pnpm cache delete '*'   (registry metadata)"
  echo "  rm -rf $CACHE_DIR"
  if (( ALL )); then
    echo "  rm -rf $STORE_DIR"
    echo "Packages are downloaded again by the next pnpm install. Files still linked into a"
    echo "project's node_modules keep their space, so the disk can gain less than this."
    echo "Would free: about $(human $(( STORE_KB + CACHE_KB ))) ($(( STORE_KB + CACHE_KB )) KB)"
  else
    echo "The store is kept; what store prune removes is only known when it runs."
    echo "Would free: at least $(human "$CACHE_KB") ($CACHE_KB KB)"
  fi
  exit 0
fi

# --- main -------------------------------------------------------------------
BEFORE_KB=$(usage_kb)
FREE_BEFORE_KB=$(free_kb)
echo "pnpm store: $STORE_DIR"
echo "pnpm cache: $CACHE_DIR"
echo "Together they use $(human "$BEFORE_KB") on disk."

if (( ! ASSUME_YES && ! DRY_RUN )); then
  echo
  if (( ALL )); then
    echo "This will delete the ENTIRE pnpm store and cache. Packages will be"
    echo "downloaded again the next time you run 'pnpm install'."
  else
    echo "This will remove packages no project uses, plus pnpm's caches."
  fi
  read -r -p "Continue? [y/N] " reply
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]] || { echo "Aborted."; exit 1; }
fi

echo "==> Pruning unreferenced packages (pnpm store prune)"
run pnpm store prune || echo "    'pnpm store prune' failed; continuing"

echo "==> Clearing metadata cache (pnpm cache delete)"
run pnpm cache delete '*' || echo "    'pnpm cache delete' failed; continuing"

echo "==> Removing remaining cache files"
[[ -d "$CACHE_DIR" ]] && run rm -rf -- "$CACHE_DIR"

if (( ALL )); then
  echo "==> Deleting the whole store"
  [[ -d "$STORE_DIR" ]] && run rm -rf -- "$STORE_DIR"
fi

echo
if (( DRY_RUN )); then
  echo "Dry run: nothing was deleted."
else
  AFTER_KB=$(usage_kb)
  echo "Store + cache before: $(human "$BEFORE_KB")"
  echo "Store + cache after:  $(human "$AFTER_KB")"
  echo "Removed:              $(human $(( BEFORE_KB - AFTER_KB )))"
  # Files still linked/cloned into a project's node_modules keep their blocks,
  # so the gain in free disk space can be smaller than the amount removed.
  GAIN_KB=$(( $(free_kb) - FREE_BEFORE_KB ))
  (( GAIN_KB < 0 )) && GAIN_KB=0
  echo "Free disk space gained: $(human "$GAIN_KB")"
  if (( ! ALL )) && (( AFTER_KB > 1048576 )); then
    echo
    echo "pnpm keeps the rest as its package store for future installs."
    echo "Use --all to delete that too (packages are re-downloaded when needed)."
  fi
fi
