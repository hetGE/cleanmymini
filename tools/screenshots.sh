#!/bin/bash
# Regenerates the README screenshots in docs/images/ from dry-run instances of the debug build.
#
#   tools/screenshots.sh              build (debug) and capture every image
#   tools/screenshots.sh --no-build   reuse build/CleanMyMini.app (must be a build with --simulate-estimates)
#   tools/screenshots.sh ask log      capture only these images (names below)
#
# Images: popover-light popover-dark cleaning ask log preview script settings-general
#         settings-cleaners settings-developer settings-custom settings-orbstack settings-permissions
#         settings-automatic settings-updates history about welcome
#
# Every instance runs with --dry-run (nothing is cleaned, the dry-run defaults suite is used).
# Only that instance's own window is captured (screencapture -l <window id> -o, no shadow), found
# by its PID, so nothing else on screen can end up in an image. Each PNG is then rewritten as a
# 256-colour sRGB palette image by tools/quantize-png.swift (a fraction of the size). Needs Screen Recording permission
# for the terminal. Look at every image before committing: the panes show this Mac's real
# permission status and disk size.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

BUILD=1
ONLY=()
for arg in "$@"; do
    case "$arg" in
        --no-build) BUILD=0 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        -*) echo "error: unknown option $arg" >&2; exit 2 ;;
        *) ONLY+=("$arg") ;;
    esac
done

APP_BIN="$ROOT/build/CleanMyMini.app/Contents/MacOS/CleanMyMini"
OUT="$ROOT/docs/images"
WORK="$(mktemp -d -t cleanmymini-shots)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"

[[ $BUILD == 1 ]] && tools/build-app.sh --debug

# Lists the on-screen windows of one process: "<id> <layer> <width> <height> <name>".
cat > "$WORK/winlist.swift" <<'EOF'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    print(w[kCGWindowNumber as String] ?? 0, w[kCGWindowLayer as String] ?? 0,
          b["Width"] ?? 0, b["Height"] ?? 0, w[kCGWindowName as String] ?? "")
}
EOF
xcrun swiftc -O "$WORK/winlist.swift" -o "$WORK/winlist"
# Rewrites a PNG as an 8-bit palette image in sRGB (no extra tools needed).
xcrun swiftc -O tools/quantize-png.swift -o "$WORK/quantize-png"

# Realistic estimates instead of this Mac's own (GB, decimal); Mole keeps its canned 783.1 MB.
ESTIMATES="powerlog=1.5,appleAI=2.3,xcode=9.4,homebrew=1.3,pnpm=3.8,orbstack=7.2,docker=4.7,trash=1.5"

wanted() {
    [[ ${#ONLY[@]} == 0 ]] && return 0
    local n; for n in "${ONLY[@]}"; do [[ $n == "$1" ]] && return 0; done
    return 1
}

# shot <name> <seconds to wait> <app flags…>: captures the instance's largest on-screen window,
# or with PICK_WIDTH=<points> set, its window of that width (a sheet).
shot() {
    local name="$1" wait="$2"; shift 2
    wanted "$name" || return 0
    caffeinate -u -d -t $((${wait%.*} + 10)) &
    "$APP_BIN" --dry-run --simulate-estimates "$ESTIMATES" "$@" > "$WORK/$name.log" 2>&1 &
    local pid=$!
    sleep "$wait"
    local id
    if [[ -n ${PICK_WIDTH:-} ]]; then
        id=$("$WORK/winlist" "$pid" | awk -v w="$PICK_WIDTH" '$3 == w { print $1; exit }')
    else
        id=$("$WORK/winlist" "$pid" | awk '$3 * $4 > best { best = $3 * $4; id = $1 } END { print id }')
    fi
    if [[ -z $id ]]; then
        echo "error: $name: no window found" >&2
        "$WORK/winlist" "$pid" >&2 || true
        kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
        return 1
    fi
    screencapture -x -o -l "$id" "$OUT/$name.png"
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    "$WORK/quantize-png" "$OUT/$name.png" >/dev/null
    echo "==> $OUT/$name.png ($(sips -g pixelWidth -g pixelHeight "$OUT/$name.png" | awk '/pixel/ {printf "%s ", $2}')px, $(($(stat -f %z "$OUT/$name.png") / 1024)) KB)"
}

# An install that has seen its first preview, with the default OrbStack mode (prune) and a new
# install's cleaners (the Trash is opt-in; Mole is on, so it takes the Xcode and Homebrew piles).
# Detection and the running processes are faked (--detect, --probe-processes) so the images do not
# depend on what is installed or running on this Mac (an open Xcode would hand derived data from Mole
# to the Xcode step). No cleaners of your own, except in settings-custom.
DETECT="xcode,homebrew,pnpm,npm,orbstack,docker,mole"
BASE=(--icon-device mini --show-in menubar --first-preview seen --orb-mode prune --detect "$DETECT"
      --cleaners defaults --new-cleaners-note none --mole-leave-trash on --probe-processes Finder)
COMMON=("${BASE[@]}" --custom-cleaners none)
# 0.6: about 40 weeks of made-up cleans and eight weeks of free-space readings ending now (plausible,
# not this Mac's), and a weekly schedule, for the panel's trend, History, About and Automatic Cleaning.
RHYTHM=(--history-fixture demo --trend-fixture demo --schedule weekly:sun:03:00)
CUSTOM_COMMON=("${BASE[@]}" --custom-cleaners "$ROOT/tools/fixtures/custom-cleaners.json")

# The menu bar panel, idle: 38.2 GB free of the disk.
shot popover-light 4 "${COMMON[@]}" "${RHYTHM[@]}" --appearance light --simulate-free-gb 38.2 --open-popover
shot popover-dark 4 "${COMMON[@]}" "${RHYTHM[@]}" --appearance dark --simulate-free-gb 38.2 --open-popover

# Under the 5 GB threshold: the automatic clean starts after two readings (1 s apart). The power
# log finishes, then Apple AI data holds after its first line (--dry-run-hold), so the capture
# shows one step done, one running and the rest waiting.
shot cleaning 9 "${COMMON[@]}" --appearance dark --simulate-free-gb 2.4 \
    --tick-seconds 1 --dry-run-hold appleAI --open-popover

# OrbStack and pnpm look busy: the app asks before cleaning.
shot ask 6 "${COMMON[@]}" --appearance dark --simulate-free-gb 1.9 --tick-seconds 1 \
    --probe-busy orbstack,pnpm --open-popover

# The cleaning log of an automatic clean, following Mole (the last step, canned output) midway,
# after the header lines have scrolled out of view.
shot log "${LOG_WAIT:-17.5}" "${COMMON[@]}" --appearance dark --simulate-free-gb 2.4 \
    --tick-seconds 1 --open-window log --open-window-after 2

# The Preview of every cleaner, finished (about 30 s: Mole's canned listing alone takes about 10 s), in the log window.
shot preview 32 "${COMMON[@]}" --appearance dark --simulate-free-gb 38.2 --open-preview all --open-window-after 1

# The read-only script viewer of the pnpm step, over Settings › Cleaners.
PICK_WIDTH=640 shot script 6 "${COMMON[@]}" --appearance dark --simulate-free-gb 38.2 --show-script pnpm --open-window-after 1

# Settings panes (Automatic Cleaning, History and About with the made-up history and schedule).
for pane in general cleaners developer orbstack permissions automatic history about; do
    file="settings-$pane"; [[ $pane == about ]] && file=about; [[ $pane == history ]] && file=history
    extra=(); [[ $pane == automatic || $pane == history || $pane == about ]] && extra=("${RHYTHM[@]}")
    shot "$file" 5 "${COMMON[@]}" ${extra[@]+"${extra[@]}"} --appearance dark --simulate-free-gb 38.2 \
        --open-window settings --open-window-after 1 --settings-tab "$pane"
done

# Settings › Updates offering a made-up next release (a feed file in the work folder; nothing is
# downloaded: Update is never pressed).
FEED="$WORK/feed/release.json"
mkdir -p "$WORK/feed"
cat > "$FEED" <<EOF_FEED
{"tag_name": "v1.0.0", "name": "CleanMyMini 1.0.0", "draft": false, "prerelease": false,
 "published_at": "$(date -u -v-1d +%Y-%m-%dT%H:%M:%SZ)",
 "body": "## What's new in 1.0.0\n\n- Open to everyone: the download and the source are public.\n- Install with Homebrew.\n- Small fixes and polish.\n\n## Install\n\n1. Download the zip.",
 "assets": [{"name": "CleanMyMini-1.0.0.zip", "size": 8400000, "browser_download_url": "file://$WORK/feed/CleanMyMini-1.0.0.zip"},
            {"name": "CleanMyMini-1.0.0.zip.sha256", "size": 88, "browser_download_url": "file://$WORK/feed/CleanMyMini-1.0.0.zip.sha256"}]}
EOF_FEED
shot settings-updates 7 "${COMMON[@]}" --appearance dark --simulate-free-gb 38.2 --update-feed "$FEED" --update-allow-any-location \
    --open-window settings --open-window-after 3 --settings-tab updates
# The made-up offer is remembered in the dry-run suite: forget it, or every later panel shows it.
defaults delete com.hetge.CleanMyMini.dryrun CleanMyMini.updates.v1 >/dev/null 2>&1 || true

# Settings › Your Cleaners with the sample cleaners (three folders, two commands, one not yet run by hand).
shot settings-custom 5 "${CUSTOM_COMMON[@]}" --appearance dark --simulate-free-gb 38.2 \
    --open-window settings --open-window-after 1 --settings-tab custom

# The first-run welcome on its "Found on this Mac" step (a fresh install).
PICK_WIDTH=620 shot welcome 5 --icon-device mini --show-in menubar --first-preview needed --orb-mode prune \
    --detect "$DETECT" --cleaners defaults --new-cleaners-note none --custom-cleaners none --probe-processes Finder \
    --appearance dark --simulate-free-gb 38.2 --welcome-step 2
