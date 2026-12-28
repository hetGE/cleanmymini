#!/usr/bin/env bash
#
# clean_brew.sh - reclaim disk space with Homebrew's own cleanup.
#
# Runs `brew cleanup --prune=all`: removes old versions of installed formulae and
# casks, stale lock files and every cached download (`brew --cache`). The versions
# you have installed are kept; a download is fetched again if it is ever needed.
# Nothing is uninstalled (no `brew autoremove`) and Homebrew is not updated.
#
# --skip cleanup leaves it all alone (the app passes it while Mole, which runs
# `brew cleanup` itself, is on). --dry-run is a read-only preview: Homebrew's own
# `brew cleanup --prune=all --dry-run` list, ending with one line
#   Would free: about 1.2 GB (1258291 KB)
#
# --prune-days N uses `brew cleanup --prune=N` instead: only cached downloads older
# than N days go (Settings › Developer Tools).
#
# Usage: ./clean_brew.sh [-y|--yes] [-n|--dry-run] [--skip cleanup] [--prune-days N] [-h|--help]

set -euo pipefail

ASSUME_YES=0
DRY_RUN=0
SKIP=" "
PRUNE=all

usage() {
  cat <<'EOF'
Usage: clean_brew.sh [options]

Remove old Homebrew versions and cached downloads with `brew cleanup --prune=all`.

Options:
  -y, --yes            Skip the confirmation prompt
  -n, --dry-run        Preview: list what would be removed, with sizes; change nothing
      --skip cleanup   Leave it all alone
      --prune-days N   Keep cached downloads newer than N days (brew cleanup --prune=N)
  -h, --help           Show this help
EOF
}

while (( $# )); do
  case "$1" in
    -y|--yes)     ASSUME_YES=1 ;;
    -n|--dry-run) DRY_RUN=1 ;;
    --skip)       shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; SKIP+="$1 " ;;
    --prune-days) shift; [[ "${1:-}" =~ ^[1-9][0-9]{0,3}$ ]] || { usage >&2; exit 2; }; PRUNE="$1" ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ $EUID -eq 0 ]]; then
  echo "Do not run this script as root: Homebrew refuses to run as root." >&2
  exit 1
fi

if [[ "$SKIP" == *" cleanup "* ]]; then
  echo "Homebrew cleanup: Mole handles this."
  (( DRY_RUN )) && echo "Would free: about 0.0 MB (0 KB)"
  exit 0
fi

BREW="$(command -v brew || true)"
[[ -z "$BREW" && -x /opt/homebrew/bin/brew ]] && BREW=/opt/homebrew/bin/brew
[[ -z "$BREW" && -x /usr/local/bin/brew ]] && BREW=/usr/local/bin/brew
[[ -n "$BREW" ]] || { echo "brew not found." >&2; exit 1; }

# Quiet, no update, no analytics prompt, nothing removed beyond the cleanup itself.
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_COLOR=1 \
       HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 NONINTERACTIVE=1

cd "$HOME"

# Homebrew's sizes ("12.7MB", "1.2GB", "512B") are in powers of 1024; to KB.
brew_kb() {
  awk -v s="$1" 'BEGIN {
    if (!match(s, /^[0-9.]+/)) { print 0; exit }
    n = substr(s, 1, RLENGTH); u = substr(s, RLENGTH + 1)
    m = 1 / 1024
    if (u == "KB") m = 1; else if (u == "MB") m = 1024; else if (u == "GB") m = 1048576; else if (u == "TB") m = 1073741824
    printf "%d\n", n * m
  }'
}
# Sizes in decimal units, as Finder and the app show them (KB here are 1024 bytes, as du counts).
human() { awk -v kb="$1" 'BEGIN { b = kb * 1024; if (b >= 1e9) printf "%.1f GB", b / 1e9; else printf "%.1f MB", b / 1e6 }'; }

if pgrep -fq '/Library/Homebrew/brew\.(sh|rb)' && (( ! DRY_RUN )); then
  echo "Another brew command is running. Wait for it to finish and re-run." >&2
  exit 1
fi

if (( DRY_RUN )); then
  echo "Homebrew: $BREW (cache $("$BREW" --cache 2>/dev/null || echo unknown))"
  OUT="$("$BREW" cleanup --prune="$PRUNE" --dry-run 2>&1 || true)"
  COUNT=$(printf '%s\n' "$OUT" | grep -c '^Would remove' || true)
  printf '%s\n' "$OUT" | grep '^Would remove' | head -30 | sed 's/^/  /' || true
  (( COUNT > 30 )) && echo "  … and $(( COUNT - 30 )) more"
  SIZE=$(printf '%s\n' "$OUT" | sed -n 's/.*would free approximately \([0-9.]*[KMGT]*B\).*/\1/p' | tail -1)
  KB=0
  [[ -n "$SIZE" ]] && KB=$(brew_kb "$SIZE")
  (( COUNT == 0 )) && echo "  Nothing to remove: no old versions or cached downloads."
  echo
  echo "A clean would run: brew cleanup --prune=$PRUNE"
  echo "Would free: about $(human "$KB") ($KB KB)"
  exit 0
fi

if (( ! ASSUME_YES )); then
  read -r -p "Run brew cleanup --prune=$PRUNE? [y/N] " reply
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]] || { echo "Aborted."; exit 1; }
fi

echo "==> brew cleanup --prune=$PRUNE"
"$BREW" cleanup --prune="$PRUNE"
