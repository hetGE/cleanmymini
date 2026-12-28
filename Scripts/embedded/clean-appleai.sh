#!/bin/zsh -f
# Run as yourself. Only system asset removal uses sudo.
#   ~/Apps/clean-appleai.sh                         # confirm full cleanup
#   ~/Apps/clean-appleai.sh --dry-run
#   ~/Apps/clean-appleai.sh --force                 # user logs and caches
#   ~/Apps/clean-appleai.sh --force --assets        # also remove model bundles
#   ~/Apps/clean-appleai.sh --dry-run --user-only   # preview of user data only
# macOS may recreate streams or download assets again. Removing CodeLM and
# Siri voices can affect coding assistance and speech in other applications.

emulate -LR zsh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
force=0 dry=0 assets=0 failed=0 confirm=0 useronly=0
if (( $# == 0 )); then
  force=1 assets=1 confirm=1
fi
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry=1 ;;
    --force) force=1 ;;
    --assets) assets=1 ;;
    --user-only) useronly=1 ;;
    -h|--help) head -8 "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done
if (( EUID == 0 )); then
  echo "Run as your own account without sudo. The script requests sudo for assets." >&2
  exit 2
fi
(( dry )) && force=0
lib="$HOME/Library"
root=/System/Library/AssetsV2
typeset -a personal bundles
personal=() bundles=()

# Don't follow redirected directories, including intermediate symlinks.
collect() {
  local group=$1 item
  shift
  for item in "$@"; do
    if [[ ${item:A} != "$item" || -L "$item" ]]; then
      echo "Skipping redirected path: $item" >&2
      failed=1
      continue
    fi
    if [[ $group == user ]]; then
      personal+=("$item")
    else
      bundles+=("$item")
    fi
  done
}

for dir in "$lib/Biome"/{streams,streams/restricted,streams/public,databases,sets/Default,compute}; do
  collect user "$dir"/(Siri|AppleIntelligence|GenerativeModels|IntelligenceEngine|IntelligenceFlow|ModelCatalog|WritingTools|VisualIntelligence|ProactiveHarvesting|TextUnderstanding).*(N)
done
for dir in "$lib"/{Caches,Logs}; do
  collect user "$dir"/com.apple.(siri|siri.*|Siri|Siri.*|sirittsd|assistantd|AssistantServices|VisualIntelligenceCore|visualintelligenced|intelligenceflowd|generativemodelsd|modelcatalogd|proactive.eventtracker)(N)
done
collect user "$lib/Logs/DiagnosticReports"/(assistantd|Siri|siriactionsd|sirittsd|intelligenceflowd|generativemodelsd|visualintelligenced)[-_]*.(ips|crash|hang|spin)(N.)

# Keep MobileAsset manifests, shared speech recognition, translation and
# accessibility resources. Only remove downloaded .asset directories.
# --user-only leaves the system model bundles out (CleanMyMini's root helper lists
# and removes those itself).
(( useronly )) && assets=0
for dir in "$root"/com_apple_MobileAsset_UAF_(Siri_*|FM_*|IF_Planner*|Photos_MagicCleanup|SafariBrowsingAssistant|SummarizationKitConfiguration|TKModelMessages)(N/); do
  (( useronly )) && break
  collect system "$dir"/*.asset(N/) "$dir"/purpose_*/*.asset(N/)
done

report() {
  local title=$1
  shift
  echo "$title ($#)"
  if (( $# )); then
    du -sch "$@" || failed=1
  fi
}
report "User history and caches" "${personal[@]}"
(( useronly )) || report "System model bundles" "${bundles[@]}"
if (( ! force )); then
  # One summary line: what --force (plus --assets for the bundles) would remove, in KB.
  kb=0
  if (( $#personal + $#bundles )); then
    kb=$( { du -sk -- "${personal[@]}" "${bundles[@]}" 2>/dev/null || true; } | awk '{ s += $1 } END { print s + 0 }')
  fi
  echo "Preview only. Use --force for user data or --force --assets for both."
  echo "Would free: about $(awk -v kb=$kb 'BEGIN { if (kb >= 1048576) printf "%.1f GB", kb/1048576; else printf "%.1f MB", kb/1024 }') ($kb KB)"
  exit $failed
fi
if (( confirm )); then
  if (( ! $#personal && ! $#bundles )); then
    echo "Nothing to remove."
    exit $failed
  fi
  printf 'Permanently delete all listed user data and system model bundles? [y/N] ' >&2
  if ! read -r answer || [[ ${answer:l} != (y|yes) ]]; then
    echo "Cancelled. Nothing removed."
    exit 0
  fi
fi
if (( assets && $#bundles )); then
  sudo -v || exit 1
fi
if (( $#personal )); then
  rm -rf -- "${personal[@]}" || failed=1
fi
if (( assets && $#bundles )); then
  sudo /bin/rm -rf -- "${bundles[@]}" || failed=1
fi
if (( failed )); then
  echo "Cleanup incomplete. Review errors above. macOS may protect some files." >&2
  exit 1
fi
echo "Cleanup finished. Run --dry-run to check for regenerated data."
