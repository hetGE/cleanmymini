#!/bin/bash
# Builds, assembles and signs build/CleanMyMini.app.
#
#   tools/build-app.sh            release build
#   tools/build-app.sh --debug    debug build
#   tools/build-app.sh --install  also copy to /Applications (quits a running copy first)
#
# Env: SIGN_IDENTITY overrides the signing identity (name or SHA-1).
#      DEVELOPER_DIR defaults to /Applications/Xcode.app/Contents/Developer.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG=release
INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --debug) CONFIG=debug ;;
        --install) INSTALL=1 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) echo "error: unknown option $arg" >&2; exit 2 ;;
    esac
done

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

APP_ID="com.hetge.CleanMyMini"
DAEMON_ID="com.hetge.CleanMyMini.daemon"
APP="$ROOT/build/CleanMyMini.app"

# --- 1. build --------------------------------------------------------------
echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --product CleanMyMini
swift build -c "$CONFIG" --product CleanMyMiniDaemon
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

# --- 2. assemble -----------------------------------------------------------
echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/scripts" "$APP/Contents/Library/LaunchDaemons"
cp "$BIN/CleanMyMini" "$APP/Contents/MacOS/CleanMyMini"
cp "$BIN/CleanMyMiniDaemon" "$APP/Contents/MacOS/CleanMyMiniDaemon"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [[ ! -f "$ROOT/Resources/AppIcon.icns" ]]; then
    echo "error: Resources/AppIcon.icns is missing; run: swift tools/make-icon.swift" >&2
    exit 1
fi
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# The app icon around each Mac, light and dark, shown inside the app (Settings > General > Icon).
# Optional: without them the app shows the bundle's icon.
if compgen -G "$ROOT/Resources/DeviceIcons/AppIcon-*-light.png" >/dev/null; then
    mkdir -p "$APP/Contents/Resources/DeviceIcons"
    cp "$ROOT"/Resources/DeviceIcons/AppIcon-*-light.png "$ROOT"/Resources/DeviceIcons/AppIcon-*-dark.png \
        "$APP/Contents/Resources/DeviceIcons/"
else
    echo "warning: Resources/DeviceIcons is missing; run: swift tools/make-icon.swift" >&2
fi
cp "$ROOT/Resources/$DAEMON_ID.plist" "$APP/Contents/Library/LaunchDaemons/$DAEMON_ID.plist"
for s in "$ROOT"/Scripts/embedded/*.sh; do
    install -m 755 "$s" "$APP/Contents/Resources/scripts/"
done
plutil -lint "$APP/Contents/Info.plist" "$APP/Contents/Library/LaunchDaemons/$DAEMON_ID.plist" >/dev/null

# --- 3. signing identity ---------------------------------------------------
IDENTITIES="$(security find-identity -v -p codesigning || true)"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    IDENTITY="$SIGN_IDENTITY"
else
    IDENTITY="$(printf '%s\n' "$IDENTITIES" | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n1)"
    if [[ -z "$IDENTITY" ]]; then
        IDENTITY="$(printf '%s\n' "$IDENTITIES" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n1)"
    fi
fi
if [[ -z "$IDENTITY" ]]; then
    echo "error: no 'Developer ID Application' or 'Apple Development' signing identity found." >&2
    echo "       Ad-hoc signing is not usable: the root daemon refuses clients without a team ID." >&2
    echo "       Install a certificate (Xcode > Settings > Accounts) or set SIGN_IDENTITY." >&2
    exit 1
fi

TIMESTAMP="--timestamp=none"
DISPLAY_ID="$IDENTITY"
if [[ "$IDENTITY" != *:* ]]; then
    # A hash was given; look up its name for the timestamp decision and the log.
    DISPLAY_ID="$(printf '%s\n' "$IDENTITIES" | grep -F "$IDENTITY" | sed -n 's/.*"\(.*\)".*/\1/p' | head -n1)"
    DISPLAY_ID="${DISPLAY_ID:-$IDENTITY}"
fi
if [[ "$DISPLAY_ID" == "Developer ID Application:"* ]]; then
    TIMESTAMP="--timestamp"
fi
echo "==> signing with: $DISPLAY_ID ($TIMESTAMP)"

# --- 4. sign: daemon first, then the app -----------------------------------
codesign --force --options runtime $TIMESTAMP --identifier "$DAEMON_ID" \
    --sign "$IDENTITY" "$APP/Contents/MacOS/CleanMyMiniDaemon"
codesign --force --options runtime $TIMESTAMP --identifier "$APP_ID" \
    --sign "$IDENTITY" "$APP"

# --- 5. verify -------------------------------------------------------------
echo "==> verifying"
codesign --verify --deep --strict --verbose=2 "$APP"

field() { # field <binary-or-bundle> <key>
    codesign -dvv "$1" 2>&1 | sed -n "s/^$2=//p" | head -n1
}
APP_IDENT="$(field "$APP" Identifier)"
APP_TEAM="$(field "$APP" TeamIdentifier)"
D_IDENT="$(field "$APP/Contents/MacOS/CleanMyMiniDaemon" Identifier)"
D_TEAM="$(field "$APP/Contents/MacOS/CleanMyMiniDaemon" TeamIdentifier)"
echo "    app:    Identifier=$APP_IDENT TeamIdentifier=$APP_TEAM"
echo "    daemon: Identifier=$D_IDENT TeamIdentifier=$D_TEAM"

if [[ -z "$APP_TEAM" || "$APP_TEAM" == "not set" || -z "$D_TEAM" || "$D_TEAM" == "not set" ]]; then
    echo "error: a binary has no team identifier; the daemon would refuse the app." >&2
    exit 1
fi
if [[ "$APP_TEAM" != "$D_TEAM" ]]; then
    echo "error: team identifiers differ (app $APP_TEAM, daemon $D_TEAM)." >&2
    exit 1
fi
if [[ "$APP_IDENT" != "$APP_ID" || "$D_IDENT" != "$DAEMON_ID" ]]; then
    echo "error: unexpected signing identifiers." >&2
    exit 1
fi
echo "==> built $APP"

# --- 6. install (optional) -------------------------------------------------
if [[ "$INSTALL" == 1 ]]; then
    DEST="/Applications/CleanMyMini.app"
    if pgrep -x CleanMyMini >/dev/null 2>&1; then
        echo "==> quitting the running CleanMyMini"
        osascript -e "tell application id \"$APP_ID\" to quit" >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do
            pgrep -x CleanMyMini >/dev/null 2>&1 || break
            sleep 0.5
        done
        if pgrep -x CleanMyMini >/dev/null 2>&1; then
            echo "error: CleanMyMini is still running; quit it and run again." >&2
            exit 1
        fi
    fi
    echo "==> installing to $DEST"
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    codesign --verify --deep --strict "$DEST"
    echo "==> installed. Open it once from /Applications, then install the root helper from its settings."
fi
