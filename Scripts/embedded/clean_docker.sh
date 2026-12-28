#!/usr/bin/env bash
#
# clean_docker.sh - reclaim disk space in Docker Desktop with Docker's own prune.
#
# Only for Docker Desktop (OrbStack has its own step), and only while Docker
# Desktop is already running: it is never started, stopped or quit. Every docker
# command is sent to Docker Desktop's own engine socket
# (~/.docker/run/docker.sock), whatever the current docker context is.
#
#   images        `docker system prune -af`: unused images, stopped containers,
#                 unused networks (and, unless skipped, the build cache)
#   build-cache   `docker builder prune -af`
#
# Volumes are NEVER removed. --skip build-cache leaves the build cache alone: the
# app passes it while Mole is on, because Mole prunes it when the current docker
# context is Docker Desktop. If the context points elsewhere (OrbStack), Mole does
# not reach Docker Desktop, so this script prunes the build cache anyway and says so.
#
# --dry-run is a read-only preview (`docker system df`), ending with one line
#   Would free: about 2.4 GB (2516582 KB)
#
# Usage: ./clean_docker.sh [-y|--yes] [-n|--dry-run] [--skip <pile>]... [-h|--help]

set -euo pipefail

ASSUME_YES=0
DRY_RUN=0
SKIP=" "

usage() {
  cat <<'EOF'
Usage: clean_docker.sh [options]

Remove unused Docker Desktop images, stopped containers, unused networks and the
build cache. Volumes are kept. Docker Desktop must already be running.

Options:
  -y, --yes            Skip the confirmation prompt
  -n, --dry-run        Preview: list what would be removed, with sizes; change nothing
      --skip <pile>    Leave a pile alone: build-cache, images (repeatable)
  -h, --help           Show this help
EOF
}

while (( $# )); do
  case "$1" in
    -y|--yes)     ASSUME_YES=1 ;;
    -n|--dry-run) DRY_RUN=1 ;;
    --skip)       shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; SKIP+="$1 " ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ $EUID -eq 0 ]]; then
  echo "Do not run this script as root. Run it as the user who runs Docker Desktop." >&2
  exit 1
fi

skipped() { [[ "$SKIP" == *" $1 "* ]]; }

SOCKET="${CLEANMYMINI_DOCKER_SOCKET:-$HOME/.docker/run/docker.sock}"
DOCKER="${CLEANMYMINI_DOCKER:-}"
[[ -n "$DOCKER" ]] || for d in /Applications/Docker.app/Contents/Resources/bin/docker "$HOME/Applications/Docker.app/Contents/Resources/bin/docker"; do
  [[ -x "$d" ]] && { DOCKER="$d"; break; }
done
# (CLEANMYMINI_DOCKER and CLEANMYMINI_DOCKER_SOCKET exist for the tests' fake engine.)
# Docker Desktop's own docker command only (OrbStack ships a `docker` too).
[[ -n "$DOCKER" ]] || { echo "Docker Desktop's docker command was not found: is Docker Desktop installed?" >&2; exit 1; }

# A command with a time limit (macOS has no `timeout`).
limited() {
  local secs="$1"; shift
  "$@" & local pid=$!
  # The watcher's output goes nowhere, so a leftover sleep never holds the caller's pipe open.
  ( trap 'kill "$sp" 2>/dev/null; exit 0' TERM; sleep "$secs" & sp=$!; wait "$sp"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  local watcher=$!
  local rc=0
  wait "$pid" 2>/dev/null || rc=$?
  kill "$watcher" 2>/dev/null || true
  wait "$watcher" 2>/dev/null || true
  return "$rc"
}

dk() { "$DOCKER" --host "unix://$SOCKET" "$@"; }

# Docker Desktop's engine answers already. Never starts it: the socket only exists
# while it runs, and `docker info` only talks to it.
engine_up() {
  [[ -S "$SOCKET" ]] || return 1
  limited 8 dk info --format '{{.ServerVersion}}' >/dev/null 2>&1
}

# Sizes in decimal units, as Finder and the app show them (KB here are 1024 bytes, as du counts).
human() { awk -v kb="$1" 'BEGIN { b = kb * 1024; if (b >= 1e9) printf "%.1f GB", b / 1e9; else printf "%.1f MB", b / 1e6 }'; }
# A docker size such as "1.234GB (50%)", "512kB" or "0B" in KB (docker counts in powers of 1000).
docker_kb() {
  awk -v s="$1" 'BEGIN {
    if (!match(s, /^[0-9.]+/)) { print 0; exit }
    n = substr(s, 1, RLENGTH); u = substr(s, RLENGTH + 1); sub(/[ (].*/, "", u)
    m = 1
    if (u == "kB" || u == "KB") m = 1e3; else if (u == "MB") m = 1e6
    else if (u == "GB") m = 1e9; else if (u == "TB") m = 1e12
    printf "%d\n", n * m / 1024
  }'
}

# Mole prunes the build cache of the current docker context only.
MOLE_REACHES_DESKTOP=0
if skipped build-cache; then
  host="$(limited 5 "$DOCKER" context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null || true)"
  [[ "$host" == "unix://$SOCKET" ]] && MOLE_REACHES_DESKTOP=1
fi
CACHE_OURS=1
if skipped build-cache && (( MOLE_REACHES_DESKTOP )); then CACHE_OURS=0; fi

if ! engine_up; then
  echo "Docker Desktop is not running, so there is nothing to prune now (it is never started for this)."
  (( DRY_RUN )) && echo "Would free: about 0.0 MB (0 KB)"
  exit 0
fi

if (( DRY_RUN )); then
  echo "Preview: nothing is deleted, and Docker Desktop is not started, stopped or quit."
  echo "Docker Desktop is running."
  DF="$(limited 20 dk system df --format '{{.Type}}\t{{.TotalCount}}\t{{.Size}}\t{{.Reclaimable}}' 2>/dev/null || true)"
  KB=0
  if [[ -n "$DF" ]]; then
    echo
    echo "Docker data (docker system df):"
    printf '  %-14s %6s %10s  %s\n' TYPE TOTAL SIZE RECLAIMABLE
    while IFS=$'\t' read -r type count size recl; do
      printf '  %-14s %6s %10s  %s\n' "$type" "$count" "$size" "$recl"
      [[ "$type" == *olume* ]] && continue                     # never removed
      if [[ "$type" == Build* ]]; then (( CACHE_OURS )) || continue
      else skipped images && continue; fi
      KB=$(( KB + $(docker_kb "$recl") ))
    done <<< "$DF"
  else
    echo "Docker did not report its data."
  fi
  echo
  echo "Volumes are kept."
  skipped images || echo "A clean would remove unused images, stopped containers and unused networks."
  if (( CACHE_OURS )); then
    echo "A clean would remove the build cache (docker builder prune -af)."
    skipped build-cache && echo "(Mole is on, but the current docker context is not Docker Desktop, so Mole would not reach it.)"
  else
    echo "Build cache: Mole handles this."
  fi
  echo "Docker Desktop's disk image can take a while to give the space back to macOS."
  echo "Would free: about $(human "$KB") ($KB KB)"
  exit 0
fi

if (( ! ASSUME_YES )); then
  read -r -p "Remove unused Docker Desktop images and build cache? Volumes are kept. [y/N] " reply
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]] || { echo "Aborted."; exit 1; }
fi

OK=1
if ! skipped images; then
  if (( CACHE_OURS )); then
    echo "==> docker system prune -af (unused images, stopped containers, unused networks, build cache)"
    dk system prune -af || { echo "    'docker system prune' failed"; OK=0; }
  else
    # system prune would take the build cache too; leave that to Mole.
    echo "==> Removing stopped containers, unused images and networks (build cache left to Mole)"
    dk container prune -f || OK=0
    dk image prune -af || OK=0
    dk network prune -f || OK=0
  fi
fi
if (( CACHE_OURS )); then
  echo "==> docker builder prune -af"
  dk builder prune -af || { echo "    'docker builder prune' failed"; OK=0; }
else
  echo "Build cache: Mole handles this."
fi
echo "Volumes were kept."
(( OK )) || exit 1
