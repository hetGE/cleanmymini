#!/usr/bin/env bash
#
# clean_orb.sh - quit OrbStack and erase everything it stores.
#
# Removes ALL OrbStack data: Docker images, build cache, containers, volumes,
# Kubernetes data and Linux machines, plus OrbStack's logs and caches.
# OrbStack settings (config, license login) are preserved.
#
# Uses OrbStack's own CLI (`orbctl stop`, `orbctl reset --yes`) and falls back
# to deleting the disk image directly if the CLI is unavailable or fails.
#
# With --prune it keeps volumes, Kubernetes data and Linux machines and only
# runs `docker system prune -af` and `docker builder prune -af` (unused images,
# stopped containers, unused networks, build cache). OrbStack is started for
# this if it was stopped, and stopped again afterwards.
#
# --dry-run is a read-only preview: it lists OrbStack's files with their sizes
# and, while OrbStack runs, `docker system df` and `orbctl list`; it never
# starts, stops or quits OrbStack. It ends with one line such as
#   Would free: about 6.7 GB (7025459 KB)
# ("up to" in prune mode while OrbStack is stopped: unused images cannot be
# measured without starting it).
#
# sudo is NOT required: every file OrbStack stores belongs to your user.
# If the script is started with sudo anyway, it drops back to the invoking
# user, because OrbStack must not be controlled as root.
#
# Usage: ./clean_orb.sh [-p|--prune] [-y|--yes] [-n|--dry-run] [-s|--start] [-h|--help]

set -euo pipefail

ASSUME_YES=0
DRY_RUN=0
START_AFTER=0
PRUNE=0

usage() {
  cat <<'EOF'
Usage: clean_orb.sh [options]

Quit OrbStack, then permanently delete everything it stores (Docker images,
build cache, containers, volumes, Kubernetes data, Linux machines, logs, caches).
Settings are kept. Run as your normal user; sudo is not needed.

With --prune, keep volumes, Kubernetes data and Linux machines; only remove
unused images, stopped containers, unused networks and the build cache.

Options:
  -p, --prune     Prune instead of erasing everything (keeps volumes/machines)
  -y, --yes       Skip the confirmation prompt
  -n, --dry-run   Preview: list what would be removed, with sizes; change nothing
  -s, --start     Start OrbStack again when finished (with --prune: leave
                  OrbStack running even if this script started it)
  -h, --help      Show this help
EOF
}

for arg in "$@"; do
  case "$arg" in
    -y|--yes)     ASSUME_YES=1 ;;
    -n|--dry-run) DRY_RUN=1 ;;
    -s|--start)   START_AFTER=1 ;;
    -p|--prune)   PRUNE=1 ;;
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
  echo "Do not run this script as root. Run it as the user who owns OrbStack." >&2
  exit 1
fi

[[ "$(uname -s)" == "Darwin" ]] || { echo "This script is for macOS only." >&2; exit 1; }

# --- locations --------------------------------------------------------------
ORBCTL="$(command -v orbctl || true)"
[[ -z "$ORBCTL" && -x "$HOME/.orbstack/bin/orbctl" ]] && ORBCTL="$HOME/.orbstack/bin/orbctl"
[[ -z "$ORBCTL" && -x /Applications/OrbStack.app/Contents/MacOS/bin/orbctl ]] &&
  ORBCTL=/Applications/OrbStack.app/Contents/MacOS/bin/orbctl

shopt -s nullglob
DATA_DIRS=("$HOME/Library/Group Containers/"*.dev.orbstack/data)
shopt -u nullglob

# Logs and caches (safe to delete; recreated on demand).
EXTRA_PATHS=(
  "$HOME/.orbstack/log"
  "$HOME/Library/Caches/dev.kdrag0n.MacVirt"
  "$HOME/Library/Caches/dev.orbstack.OrbStack"
  "$HOME/Library/Logs/OrbStack"
  "$HOME/Library/HTTPStorages/dev.kdrag0n.MacVirt"
)
# NOTE: ~/OrbStack is a live NFS mount of the VM, never a real folder. It is
# deliberately not touched here; it disappears when OrbStack stops.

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
  for p in ${DATA_DIRS[@]+"${DATA_DIRS[@]}"} "${EXTRA_PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
    total=$(( total + ${kb:-0} ))
  done
  echo "$total"
}

# Sizes in decimal units, as Finder and the app show them (KB here are 1024 bytes, as du counts).
human() { awk -v kb="$1" 'BEGIN { b = kb * 1024; if (b >= 1e9) printf "%.1f GB", b / 1e9; else printf "%.1f MB", b / 1e6 }'; }

orb_running() {
  [[ -n "$ORBCTL" ]] && [[ "$("$ORBCTL" status 2>/dev/null)" == "Running" ]] && return 0
  pgrep -qf 'OrbStack Helper.*vmgr' && return 0
  return 1
}

quit_orbstack() {
  echo "==> Quitting OrbStack"
  if pgrep -qx OrbStack; then
    run osascript -e 'tell application id "dev.kdrag0n.MacVirt" to quit' 2>/dev/null ||
      run osascript -e 'quit app "OrbStack"' 2>/dev/null || true
  fi
  [[ -n "$ORBCTL" ]] && { run "$ORBCTL" stop || true; }
  (( DRY_RUN )) && return 0

  local i
  for i in {1..30}; do
    orb_running || pgrep -qx OrbStack || return 0
    sleep 1
  done
  echo "    OrbStack is still running; force-stopping it"
  pkill -x OrbStack 2>/dev/null || true
  pkill -f 'OrbStack Helper' 2>/dev/null || true
  sleep 2
  if orb_running; then
    echo "Could not stop OrbStack. Quit it manually and re-run." >&2
    exit 1
  fi
}

find_docker() {
  local d
  d="$(command -v docker || true)"
  [[ -z "$d" && -x "$HOME/.orbstack/bin/docker" ]] && d="$HOME/.orbstack/bin/docker"
  [[ -z "$d" && -x /Applications/OrbStack.app/Contents/MacOS/xbin/docker ]] &&
    d=/Applications/OrbStack.app/Contents/MacOS/xbin/docker
  echo "$d"
}

# Every docker command goes to OrbStack's own engine, whatever the current docker context is: with
# Docker Desktop as the context, a plain `docker system prune` would prune Docker Desktop instead (0.9).
ORB_SOCKET="$HOME/.orbstack/run/docker.sock"

# du exits 1 on an unreadable entry but still prints the total; never let that end the preview.
path_kb() { { du -sk "$1" 2>/dev/null || true; } | awk '{ kb = $1 } END { print kb + 0 }'; }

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

# --- preview (--dry-run): read-only ---------------------------------------
# Never starts, stops or quits OrbStack: docker and orbctl are asked only while it runs.
orb_preview() {
  local total_kb=0 kb p running=0 df_out="" machines="" docker type count size recl recl_kb=0
  echo "Preview: nothing is deleted, and OrbStack is not started, stopped or quit."
  if orb_running; then running=1; echo "OrbStack is running."; else echo "OrbStack is stopped."; fi
  echo
  echo "OrbStack's files:"
  for p in ${DATA_DIRS[@]+"${DATA_DIRS[@]}"} "${EXTRA_PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    kb=$(path_kb "$p")
    total_kb=$(( total_kb + kb ))
    printf '  %10s  %s\n' "$(human "$kb")" "$p"
  done
  (( total_kb > 0 )) || echo "  (none found)"

  docker="$(find_docker)"
  if (( running )) && [[ -n "$docker" ]]; then
    df_out="$("$docker" --host "unix://$ORB_SOCKET" system df --format '{{.Type}}\t{{.TotalCount}}\t{{.Size}}\t{{.Reclaimable}}' 2>/dev/null || true)"
    if [[ -n "$df_out" ]]; then
      echo
      echo "Docker data (docker system df):"
      printf '  %-14s %6s %10s  %s\n' TYPE TOTAL SIZE RECLAIMABLE
      while IFS=$'\t' read -r type count size recl; do
        printf '  %-14s %6s %10s  %s\n' "$type" "$count" "$size" "$recl"
        # docker system prune -af and builder prune -af never touch volumes.
        [[ "$type" == *olume* ]] && continue
        recl_kb=$(( recl_kb + $(docker_kb "$recl") ))
      done <<< "$df_out"
    fi
  fi
  if (( running )) && [[ -n "$ORBCTL" ]]; then
    machines="$("$ORBCTL" list 2>/dev/null || true)"
    if [[ -n "$machines" ]]; then
      echo
      echo "Linux machines (orbctl list):"
      while IFS= read -r p; do echo "  $p"; done <<< "$machines"
    fi
  fi

  echo
  if (( PRUNE )); then
    echo "Mode: prune. Volumes, Kubernetes data and Linux machines are kept."
    echo "A clean would run: docker system prune -af, then docker builder prune -af"
    echo "(unused images, stopped containers, unused networks, build cache)."
    (( running )) || echo "OrbStack would be started for this and stopped again afterwards."
    if [[ -n "$df_out" ]]; then
      echo "OrbStack's disk image can take a while to give the space back to macOS."
      echo "Would free: about $(human "$recl_kb") ($recl_kb KB)"
    else
      if (( running )); then
        echo "Docker did not report its data, so the unused part cannot be measured."
      else
        echo "Unused images and build cache can only be measured while OrbStack runs."
      fi
      echo "Would free: up to $(human "$total_kb") ($total_kb KB)"
    fi
  else
    echo "Mode: full reset. All containers, images, build cache, volumes, Kubernetes data"
    echo "and Linux machines are deleted; OrbStack's settings are kept."
    echo "A clean would quit OrbStack, run orbctl reset --yes, then remove the files above."
    echo "Would free: about $(human "$total_kb") ($total_kb KB)"
  fi
}

if (( DRY_RUN )); then
  orb_preview
  exit 0
fi

# --- prune mode (--prune) -------------------------------------------------
# Keeps volumes, Kubernetes data and Linux machines. Needs the Docker engine,
# so OrbStack is started if it is stopped, and stopped again only if this
# script was the one that started it.
if (( PRUNE )); then
  DOCKER="$(find_docker)"
  [[ -n "$ORBCTL" ]] || { echo "orbctl not found; cannot prune." >&2; exit 1; }
  [[ -n "$DOCKER" ]] || { echo "docker not found; cannot prune." >&2; exit 1; }

  BEFORE_KB=$(usage_kb)
  echo "OrbStack currently uses $(human "$BEFORE_KB") on disk."

  if (( ! ASSUME_YES && ! DRY_RUN )); then
    echo
    echo "This will delete all unused Docker images, stopped containers, unused"
    echo "networks and the build cache. Volumes and Linux machines are kept."
    read -r -p "Continue? [y/N] " reply
    [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]] || { echo "Aborted."; exit 1; }
  fi

  STARTED_BY_US=0
  if ! orb_running; then
    echo "==> Starting OrbStack (it is stopped)"
    run "$ORBCTL" start
    STARTED_BY_US=1
  fi
  # Its engine's socket appears a moment after it starts.
  for _ in {1..30}; do [[ -S "$ORB_SOCKET" ]] && break; sleep 1; done

  PRUNE_OK=1
  echo "==> Removing unused images, stopped containers and networks"
  run "$DOCKER" --host "unix://$ORB_SOCKET" system prune -af || { echo "    'docker system prune' failed"; PRUNE_OK=0; }
  echo "==> Removing build cache"
  run "$DOCKER" --host "unix://$ORB_SOCKET" builder prune -af || { echo "    'docker builder prune' failed"; PRUNE_OK=0; }

  if (( STARTED_BY_US && ! START_AFTER )); then
    echo "==> Stopping OrbStack again (this script started it)"
    run "$ORBCTL" stop || true
  fi

  AFTER_KB=$(usage_kb)
  echo
  if (( DRY_RUN )); then
    echo "Dry run: nothing was deleted."
  else
    echo "Before: $(human "$BEFORE_KB")"
    echo "After:  $(human "$AFTER_KB")"
    echo "(OrbStack's disk image can take a while to give freed blocks back to macOS.)"
  fi
  (( PRUNE_OK )) || exit 1
  exit 0
fi

# --- main -------------------------------------------------------------------
BEFORE_KB=$(usage_kb)
echo "OrbStack currently uses $(human "$BEFORE_KB") on disk."

if (( ! ASSUME_YES && ! DRY_RUN )); then
  echo
  echo "This will PERMANENTLY delete all Docker images, build cache, containers,"
  echo "volumes, Kubernetes data and Linux machines stored by OrbStack."
  read -r -p "Continue? [y/N] " reply
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]] || { echo "Aborted."; exit 1; }
fi

# 1. Quit OrbStack first.
quit_orbstack

# 2. Erase data with OrbStack's own reset command.
echo "==> Erasing OrbStack data"
RESET_OK=0
if [[ -n "$ORBCTL" ]]; then
  if run "$ORBCTL" reset --yes; then
    RESET_OK=1
  else
    echo "    'orbctl reset' failed; falling back to manual deletion"
  fi
else
  echo "    orbctl not found; deleting data files directly"
fi

# 3. Make sure it is stopped again (reset may bring the service back up).
if (( ! DRY_RUN )) && { orb_running || pgrep -qx OrbStack; }; then
  quit_orbstack
fi

# 4. Remove whatever is left of the disk images, plus logs and caches.
#    OrbStack recreates empty images on its next start.
echo "==> Removing leftover disk images, logs and caches"
for d in ${DATA_DIRS[@]+"${DATA_DIRS[@]}"}; do
  for f in "$d"/data.img.raw "$d"/data.img "$d"/swap.img; do
    [[ -e "$f" ]] && run rm -f -- "$f"
  done
done
for p in "${EXTRA_PATHS[@]}"; do
  [[ -e "$p" ]] && run rm -rf -- "$p"
done

# 5. Report.
AFTER_KB=$(usage_kb)
echo
if (( DRY_RUN )); then
  echo "Dry run: nothing was deleted. $(human "$BEFORE_KB") would be freed."
else
  echo "Before: $(human "$BEFORE_KB")"
  echo "After:  $(human "$AFTER_KB")"
  echo "Freed:  $(human $(( BEFORE_KB - AFTER_KB )))"
  (( RESET_OK )) || echo "(Data was removed manually rather than via 'orbctl reset'.)"
fi

if (( START_AFTER )); then
  echo "==> Starting OrbStack"
  if [[ -n "$ORBCTL" ]]; then run "$ORBCTL" start; else run open -a OrbStack; fi
fi
