#!/bin/zsh
# Reset macOS power telemetry DB (PerfPowerServices / powerlog) when it grows too large.
# The daemon recreates an empty DB automatically. Only historical battery/energy
# stats are lost (Battery/Energy history graphs in System Settings).
#
# Usage:
#   sudo ~/Apps/clean-powerlog.sh            # delete if larger than threshold (default 1 GB)
#   sudo ~/Apps/clean-powerlog.sh --force    # delete regardless of size
#   ~/Apps/clean-powerlog.sh --dry-run       # just show sizes and what a run would remove
#                                            # (the folder is only readable by root: use sudo for sizes)
#   MIN_GB=5 sudo -E ~/Apps/clean-powerlog.sh

set -euo pipefail

DIR="/private/var/db/powerlog/Library/PerfPowerTelemetry/BackgroundProcessing"
DB="$DIR/CurrentBackgroundProcessingDB.BGSQL"
SERVICE="system/com.apple.PerfPowerServices"
MIN_GB="${MIN_GB:-1}"

force=0 dry=0
for arg in "$@"; do
  case "$arg" in
    --force) force=1 ;;
    --dry-run) dry=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

echo "powerlog total: $(du -sh /private/var/db/powerlog 2>/dev/null | cut -f1)"
if (( dry )) && [[ ! -r "$DIR" ]]; then
  # Not readable without root: say so rather than "not found". Nothing is changed.
  echo "Cannot read $DIR without root; run the preview with sudo to see the size."
  echo "Would free: unknown"
  exit 0
fi
if [[ ! -f "$DB" ]]; then
  echo "DB not found: $DB (nothing to do)"
  exit 0
fi

size_bytes=$(stat -f %z "$DB")
size_gb=$(( size_bytes / 1024 / 1024 / 1024 ))
echo "DB size: $(du -h "$DB" | cut -f1)  ($DB)"

if (( dry )); then
  # Same rule as a run: delete only when larger than MIN_GB (or with --force).
  if (( force || size_gb >= MIN_GB )); then
    kb=$( { du -sk "$DB" "$DB-wal" "$DB-shm" 2>/dev/null || true; } | awk '{ s += $1 } END { print s + 0 }')
    echo "A run would remove the DB and its WAL/SHM files and restart PerfPowerServices."
    echo "Would free: about $(awk -v kb="$kb" 'BEGIN { if (kb >= 1048576) printf "%.1f GB", kb/1048576; else printf "%.1f MB", kb/1024 }') ($kb KB)"
  else
    echo "Below threshold (${MIN_GB} GB): a run would not delete it."
    echo "Would free: about 0 MB (0 KB)"
  fi
  exit 0
fi

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo: sudo $0 $*" >&2
  exit 1
fi

if (( ! force && size_gb < MIN_GB )); then
  echo "Below threshold (${MIN_GB} GB). Use --force to delete anyway."
  exit 0
fi

df_before=$(df -h / | awk 'NR==2 {print $4}')

echo "Removing DB + WAL/SHM..."
rm -f "$DB" "$DB-wal" "$DB-shm"

# Restart the daemon so it releases the deleted file handle (otherwise space isn't freed)
# and creates a fresh DB.
echo "Restarting PerfPowerServices..."
launchctl kickstart -k "$SERVICE" || true
sleep 3

release_handles() {
  # Find processes still holding the deleted DB open (link count 0) and terminate them;
  # launchd relaunches these system services on demand.
  local pids
  pids=$(lsof +L1 2>/dev/null | awk '/CurrentBackgroundProcessingDB/ {print $2}' | sort -u)
  [[ -z "$pids" ]] && return 0
  for pid in ${(f)pids}; do
    echo "Releasing deleted DB held by: $(ps -p $pid -o comm= | xargs basename) (pid $pid)"
    kill "$pid" 2>/dev/null || true
  done
  sleep 3
  return 1
}

if ! release_handles && ! release_handles; then
  echo "Warning: a process still holds the deleted DB open; space will be freed after a reboot." >&2
fi

echo "Free space on /: $df_before -> $(df -h / | awk 'NR==2 {print $4}')"
echo "Done."
