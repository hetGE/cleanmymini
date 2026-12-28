#!/bin/bash
# Builds, assembles and signs build/CleanMyMini.app.
#
#   tools/build-app.sh            release build
#   tools/build-app.sh --debug    debug build
#   tools/build-app.sh --install  also copy to /Applications (quits a running copy first)
#
# Env: SIGN_IDENTITY overrides the signing identity (name or SHA-1).
#      ARCHS: architectures to build (default: "arm64 x86_64" for release, a universal app since
#      0.9; this Mac's own for --debug). ARCHS=arm64 builds Apple silicon only.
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
CLI_ID="com.hetge.CleanMyMini.cli"
APP="$ROOT/build/CleanMyMini.app"

# --- 1. build --------------------------------------------------------------
# The compiler also writes the App Intents' constant values (*.swiftconstvalues), which the
# metadata step below turns into Contents/Resources/Metadata.appintents (what Xcode does for an app
# target): the protocols to gather come from the toolchain's own list.
TOOLCHAIN="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain"
mkdir -p "$ROOT/build"
PROTOCOLS="$ROOT/build/appintents-protocols.json"
plutil -extract constValueProtocols json -o "$PROTOCOLS" "$TOOLCHAIN/usr/share/swift/SwiftConstantValues/AppIntents.json"
SWIFT_FLAGS=(-Xswiftc -emit-const-values -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file
             -Xswiftc -Xfrontend -Xswiftc "$PROTOCOLS")

if [[ -z "${ARCHS:-}" ]]; then
    if [[ "$CONFIG" == release ]]; then ARCHS="arm64 x86_64"; else ARCHS="$(uname -m)"; fi
fi
ARCH_FLAGS=()
for a in $ARCHS; do ARCH_FLAGS+=(--arch "$a"); done

echo "==> swift build -c $CONFIG (${ARCHS})"
swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" "${SWIFT_FLAGS[@]}" --product CleanMyMini
swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" "${SWIFT_FLAGS[@]}" --product CleanMyMiniDaemon
swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" "${SWIFT_FLAGS[@]}" --product CleanMyMiniCLI
BIN="$(swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" "${SWIFT_FLAGS[@]}" --show-bin-path)"
# Every executable must contain exactly the architectures asked for.
for exe in CleanMyMini CleanMyMiniDaemon CleanMyMiniCLI; do
    have="$(lipo -archs "$BIN/$exe" | tr ' ' '\n' | sort | xargs)"
    want="$(printf '%s\n' $ARCHS | sort | xargs)"
    [[ "$have" == "$want" ]] || { echo "error: $exe has architectures '$have', expected '$want'" >&2; exit 1; }
done
echo "    architectures: $ARCHS"

# --- 2. assemble -----------------------------------------------------------
echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/scripts" "$APP/Contents/Library/LaunchDaemons"
cp "$BIN/CleanMyMini" "$APP/Contents/MacOS/CleanMyMini"
cp "$BIN/CleanMyMiniDaemon" "$APP/Contents/MacOS/CleanMyMiniDaemon"
# The command line tool. In Helpers, not MacOS: "cleanmymini" and "CleanMyMini" would be the same
# file name on a case-insensitive disk.
cp "$BIN/CleanMyMiniCLI" "$APP/Contents/Helpers/cleanmymini"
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
# The "What's new" window after an update shows this version's entry (0.8).
cp "$ROOT/CHANGELOG.md" "$APP/Contents/Resources/CHANGELOG.md"
for s in "$ROOT"/Scripts/embedded/*.sh; do
    install -m 755 "$s" "$APP/Contents/Resources/scripts/"
done
plutil -lint "$APP/Contents/Info.plist" "$APP/Contents/Library/LaunchDaemons/$DAEMON_ID.plist" >/dev/null

# --- 2b. App Intents metadata (Shortcuts actions) --------------------------
# Xcode runs appintentsmetadataprocessor for an app target; SwiftPM does not, so it runs here with
# the same inputs: the app module's sources, the compiler's constant values and the binary.
echo "==> App Intents metadata"
CONFIG_DIR="$([[ "$CONFIG" == debug ]] && echo Debug || echo Release)"
# The constant values are the same for every architecture: use the first one built.
INTENTS_ARCH="${ARCHS%% *}"
CONSTS_DIR="$ROOT/.build/out/Intermediates.noindex/CleanMyMini.build/$CONFIG_DIR/CleanMyMini-p.build/Objects-normal/$INTENTS_ARCH"
INTENTS_TMP="$ROOT/build/appintents"
rm -rf "$INTENTS_TMP"
mkdir -p "$INTENTS_TMP"
find "$ROOT/Sources/CleanMyMini" -name '*.swift' | sort >"$INTENTS_TMP/sources.txt"
find "$CONSTS_DIR" -name '*.swiftconstvalues' | sort >"$INTENTS_TMP/constvalues.txt"
if [[ ! -s "$INTENTS_TMP/constvalues.txt" ]] || ! grep -q '"AppIntents.AppIntent"' $(cat "$INTENTS_TMP/constvalues.txt"); then
    echo "error: no App Intents constant values in $CONSTS_DIR" >&2
    exit 1
fi
XCODE_BUILD="$(xcodebuild -version | sed -n 's/^Build version //p')"
xcrun appintentsmetadataprocessor \
    --output "$APP/Contents/Resources" \
    --toolchain-dir "$TOOLCHAIN" \
    --module-name CleanMyMini \
    --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
    --xcode-version "$XCODE_BUILD" \
    --platform-family macOS \
    --deployment-target 14.0 \
    --bundle-identifier "$APP_ID" \
    --target-triple "$INTENTS_ARCH-apple-macos14.0" \
    --binary-file "$APP/Contents/MacOS/CleanMyMini" \
    --source-file-list "$INTENTS_TMP/sources.txt" \
    --swift-const-vals-list "$INTENTS_TMP/constvalues.txt" \
    --compile-time-extraction --deployment-aware-processing --no-app-shortcuts-localization --force \
    >"$INTENTS_TMP/processor.log" 2>&1 || { cat "$INTENTS_TMP/processor.log" >&2; exit 1; }
ACTIONS="$APP/Contents/Resources/Metadata.appintents/extract.actionsdata"
for intent in CleanNowIntent PreviewCleanIntent GetFreeSpaceIntent GetLastCleanIntent; do
    plutil -extract "actions.$intent.identifier" raw -o - "$ACTIONS" >/dev/null 2>&1 ||
        { echo "error: $intent is missing from $ACTIONS" >&2; exit 1; }
done
echo "    $(plutil -extract autoShortcuts raw -o - "$ACTIONS") app shortcuts, 4 actions"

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

# --- 4. sign: daemon and command first, then the app -----------------------
codesign --force --options runtime $TIMESTAMP --identifier "$DAEMON_ID" \
    --sign "$IDENTITY" "$APP/Contents/MacOS/CleanMyMiniDaemon"
codesign --force --options runtime $TIMESTAMP --identifier "$CLI_ID" \
    --sign "$IDENTITY" "$APP/Contents/Helpers/cleanmymini"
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
C_IDENT="$(field "$APP/Contents/Helpers/cleanmymini" Identifier)"
C_TEAM="$(field "$APP/Contents/Helpers/cleanmymini" TeamIdentifier)"
echo "    app:    Identifier=$APP_IDENT TeamIdentifier=$APP_TEAM"
echo "    daemon: Identifier=$D_IDENT TeamIdentifier=$D_TEAM"
echo "    cli:    Identifier=$C_IDENT TeamIdentifier=$C_TEAM"
C_INFO="$(codesign -dvv "$APP/Contents/Helpers/cleanmymini" 2>&1)"
grep -q 'flags=.*runtime' <<<"$C_INFO" ||
    { echo "error: the command line tool is not signed with the hardened runtime." >&2; exit 1; }

if [[ -z "$APP_TEAM" || "$APP_TEAM" == "not set" || -z "$D_TEAM" || "$D_TEAM" == "not set" ]]; then
    echo "error: a binary has no team identifier; the daemon would refuse the app." >&2
    exit 1
fi
if [[ "$APP_TEAM" != "$D_TEAM" ]]; then
    echo "error: team identifiers differ (app $APP_TEAM, daemon $D_TEAM)." >&2
    exit 1
fi
if [[ "$C_TEAM" != "$APP_TEAM" ]]; then
    echo "error: team identifiers differ (app $APP_TEAM, command $C_TEAM)." >&2
    exit 1
fi
if [[ "$APP_IDENT" != "$APP_ID" || "$D_IDENT" != "$DAEMON_ID" || "$C_IDENT" != "$CLI_ID" ]]; then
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
