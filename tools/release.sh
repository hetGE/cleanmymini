#!/bin/bash
# Builds a distributable zip of CleanMyMini.app and, with --publish, a GitHub release.
#
#   tools/release.sh                      build build/release/CleanMyMini-<version>[-unnotarized].zip (+ .sha256)
#   tools/release.sh --version 0.2.0      set CFBundleShortVersionString first (--build N sets CFBundleVersion)
#   tools/release.sh --publish            also create the GitHub release v<version>
#   tools/release.sh --dry-run            print every step; build and publish nothing
#   tools/release.sh --unnotarized        skip notarisation (zip named -unnotarized, pre-release)
#
# Env: SIGN_IDENTITY   signing identity (name or SHA-1); default: a "Developer ID Application"
#                      identity, else "Apple Development" (passed on to tools/build-app.sh).
#      NOTARY_PROFILE  notarytool keychain profile (default: cleanmymini-notary).
#      NOTARY_TIMEOUT  seconds to wait for Apple's notary service in Xcode mode (default: 1800).
# Notarisation: with a local Developer ID identity and that profile, notarytool; otherwise through the
# Apple account signed in to Xcode (xcodebuild -exportArchive, method developer-id, which re-signs with
# a cloud-managed Developer ID certificate and uploads to the notary service). See
# docs/DEVELOPMENT.md > Releasing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

PLIST="$ROOT/Resources/Info.plist"
APP="$ROOT/build/CleanMyMini.app"
OUT="$ROOT/build/release"
NOTARY_PROFILE="${NOTARY_PROFILE:-cleanmymini-notary}"
PLISTBUDDY=/usr/libexec/PlistBuddy

NOTARY_TIMEOUT="${NOTARY_TIMEOUT:-1800}"

NEW_VERSION="" NEW_BUILD="" PUBLISH=0 DRY_RUN=0 UNNOTARIZED=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) NEW_VERSION="${2:?--version needs a value}"; shift ;;
        --build) NEW_BUILD="${2:?--build needs a value}"; shift ;;
        --publish) PUBLISH=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --unnotarized) UNNOTARIZED=1 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        *) echo "error: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
# run <cmd...>: print the command; run it unless --dry-run.
run() {
    printf '    $'; printf ' %q' "$@"; printf '\n'
    if [[ "$DRY_RUN" == 0 ]]; then "$@"; fi
}

if [[ -n "$NEW_VERSION" && ! "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    die "--version must look like X.Y.Z (got $NEW_VERSION)"
fi
if [[ -n "$NEW_BUILD" && ! "$NEW_BUILD" =~ ^[0-9]+$ ]]; then
    die "--build must be a number (got $NEW_BUILD)"
fi

# --- 1. version ------------------------------------------------------------
VERSION="$("$PLISTBUDDY" -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$("$PLISTBUDDY" -c 'Print :CFBundleVersion' "$PLIST")"
CHANGES_PLIST=0
[[ -n "$NEW_VERSION" && "$NEW_VERSION" != "$VERSION" ]] && CHANGES_PLIST=1
[[ -n "$NEW_BUILD" && "$NEW_BUILD" != "$BUILD" ]] && CHANGES_PLIST=1
VERSION="${NEW_VERSION:-$VERSION}"
BUILD="${NEW_BUILD:-$BUILD}"
TAG="v$VERSION"

# --- 2. repository and publish preconditions (checked before building) -----
ORIGIN_URL="$(git remote get-url origin)"
REPO="$(printf '%s\n' "$ORIGIN_URL" | sed -E 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)##; s#\.git$##')"
[[ "$REPO" =~ ^[^/]+/[^/]+$ ]] || die "cannot read a GitHub owner/repo from origin ($ORIGIN_URL)"

if [[ "$PUBLISH" == 1 ]]; then
    step "checking that $TAG can be published to $REPO"
    if [[ "$CHANGES_PLIST" == 1 ]]; then
        die "--publish with a new --version/--build: run once without --publish, commit and push the Info.plist change, then publish"
    fi
    # The Homebrew cask is rewritten by every build below (step 6b); a change to it alone is fine.
    [[ -z "$(git status --porcelain | grep -v ' packaging/homebrew/cleanmymini.rb$')" ]] || die "the working tree has uncommitted changes"
    git fetch --quiet origin
    [[ -n "$(git branch -r --contains HEAD)" ]] || die "HEAD ($(git rev-parse --short HEAD)) is not pushed to origin"
    if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || [[ -n "$(git ls-remote --tags origin "refs/tags/$TAG")" ]]; then
        die "tag $TAG already exists"
    fi
    gh auth status >/dev/null 2>&1 || die "gh is not logged in (gh auth login)"
    if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
        die "release $TAG already exists on $REPO"
    fi
fi

# --- 3. signing identity and notary profile --------------------------------
IDENTITIES="$(security find-identity -v -p codesigning || true)"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    IDENTITY="$SIGN_IDENTITY"
else
    IDENTITY="$(printf '%s\n' "$IDENTITIES" | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n1)"
    if [[ -z "$IDENTITY" ]]; then
        IDENTITY="$(printf '%s\n' "$IDENTITIES" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n1)"
    fi
fi
[[ -n "$IDENTITY" ]] || die "no signing identity found (see tools/build-app.sh)"
IDENTITY_NAME="$IDENTITY"
if [[ "$IDENTITY" != *:* ]]; then # a SHA-1 was given
    IDENTITY_NAME="$(printf '%s\n' "$IDENTITIES" | grep -F "$IDENTITY" | sed -n 's/.*"\(.*\)".*/\1/p' | head -n1)"
    IDENTITY_NAME="${IDENTITY_NAME:-$IDENTITY}"
fi
DEVELOPER_ID=0
[[ "$IDENTITY_NAME" == "Developer ID Application:"* ]] && DEVELOPER_ID=1

HAVE_PROFILE=0
if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    HAVE_PROFILE=1
fi

# NOTARIZE: 0 none, 1 notarytool (local Developer ID + profile), 2 Xcode account (xcodebuild).
if [[ "$UNNOTARIZED" == 1 ]]; then
    NOTARIZE=0
elif [[ "$DEVELOPER_ID" == 1 && "$HAVE_PROFILE" == 1 ]]; then
    NOTARIZE=1
else
    NOTARIZE=2
fi
if [[ "$NOTARIZE" != 0 ]]; then
    NAME="CleanMyMini-$VERSION"
else
    NAME="CleanMyMini-$VERSION-unnotarized"
fi
ZIP="$OUT/$NAME.zip"
SHA="$ZIP.sha256"
NOTES="$OUT/$NAME-notes.md"

step "CleanMyMini $VERSION (build $BUILD), tag $TAG, repo $REPO"
echo "    signing identity: $IDENTITY_NAME"
if [[ "$NOTARIZE" == 1 ]]; then
    echo "    notarisation:     notarytool (keychain profile $NOTARY_PROFILE)"
elif [[ "$NOTARIZE" == 2 ]]; then
    echo "    notarisation:     Xcode account (re-signed with a cloud-managed Developer ID certificate)"
else
    echo "warning: this build will NOT be notarised (--unnotarized)." >&2
    echo "         Gatekeeper blocks its first launch on other Macs; it is named -unnotarized and released as a pre-release." >&2
fi
[[ "$DRY_RUN" == 1 ]] && echo "    (dry run: nothing is changed, built or published)"

if [[ "$CHANGES_PLIST" == 1 ]]; then
    step "updating Resources/Info.plist"
    run "$PLISTBUDDY" -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
    run "$PLISTBUDDY" -c "Set :CFBundleVersion $BUILD" "$PLIST"
fi

# --- 4. build and sign (tools/build-app.sh) --------------------------------
step "building"
run env SIGN_IDENTITY="$IDENTITY" "$ROOT/tools/build-app.sh"

if [[ "$DRY_RUN" == 0 ]]; then
    BUILT_VERSION="$("$PLISTBUDDY" -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
    BUILT_BUILD="$("$PLISTBUDDY" -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
    [[ "$BUILT_VERSION" == "$VERSION" && "$BUILT_BUILD" == "$BUILD" ]] ||
        die "built app is $BUILT_VERSION ($BUILT_BUILD), expected $VERSION ($BUILD)"
    if [[ "$DEVELOPER_ID" == 1 ]]; then
        # Notarisation needs the hardened runtime and a secure timestamp on every piece of code.
        for code in "$APP" "$APP/Contents/MacOS/CleanMyMiniDaemon" "$APP/Contents/Helpers/cleanmymini"; do
            info="$(codesign -dvv "$code" 2>&1)"
            grep -q 'flags=.*runtime' <<<"$info" || die "$code is not signed with the hardened runtime"
            grep -q '^Timestamp=' <<<"$info" || die "$code has no secure timestamp"
        done
    fi
fi

# --- 5. notarise and staple ------------------------------------------------
run mkdir -p "$OUT"
if [[ "$NOTARIZE" == 1 ]]; then
    step "notarising (this usually takes a few minutes)"
    SUBMIT_ZIP="$OUT/CleanMyMini-$VERSION-submit.zip"
    run rm -f "$SUBMIT_ZIP"
    run ditto -c -k --keepParent "$APP" "$SUBMIT_ZIP"
    printf '    $ xcrun notarytool submit %q --keychain-profile %q --wait --output-format json\n' "$SUBMIT_ZIP" "$NOTARY_PROFILE"
    if [[ "$DRY_RUN" == 0 ]]; then
        RESULT="$(xcrun notarytool submit "$SUBMIT_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)" ||
            die "notarytool submit failed: $RESULT"
        STATUS="$(plutil -extract status raw -o - - <<<"$RESULT" 2>/dev/null || true)"
        SUBMISSION="$(plutil -extract id raw -o - - <<<"$RESULT" 2>/dev/null || true)"
        echo "    submission $SUBMISSION: $STATUS"
        [[ "$STATUS" == "Accepted" ]] ||
            die "notarisation was not accepted; see: xcrun notarytool log $SUBMISSION --keychain-profile $NOTARY_PROFILE"
        rm -f "$SUBMIT_ZIP"
    fi
    run xcrun stapler staple "$APP"
    run xcrun stapler validate "$APP"
    run spctl -a -vv -t exec "$APP"
elif [[ "$NOTARIZE" == 2 ]]; then
    # A minimal .xcarchive around the built app lets xcodebuild re-sign it for Developer ID and
    # notarise it with the Apple account in Xcode > Settings > Accounts (no local certificate or
    # notarytool credentials). Signing style automatic makes Xcode use (or create, if the account's
    # role allows) a cloud-managed "Developer ID Application" certificate.
    XC="$OUT/xcode"
    ARCHIVE="$XC/CleanMyMini.xcarchive"
    TEAM="7T4C477WWF"
    if [[ "$DRY_RUN" == 0 ]]; then
        TEAM="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -n1)"
        [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || die "cannot read the team identifier of $APP"
    fi
    step "archiving for Xcode distribution: $ARCHIVE"
    run rm -rf "$XC"
    run mkdir -p "$ARCHIVE/Products/Applications"
    run ditto "$APP" "$ARCHIVE/Products/Applications/CleanMyMini.app"
    if [[ "$DRY_RUN" == 0 ]]; then
        cat >"$ARCHIVE/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>ApplicationProperties</key><dict>
        <key>ApplicationPath</key><string>Applications/CleanMyMini.app</string>
        <key>Architectures</key><array>$(for a in $(lipo -archs "$APP/Contents/MacOS/CleanMyMini"); do printf '<string>%s</string>' "$a"; done)</array>
        <key>CFBundleIdentifier</key><string>com.hetge.CleanMyMini</string>
        <key>CFBundleShortVersionString</key><string>$VERSION</string>
        <key>CFBundleVersion</key><string>$BUILD</string>
        <key>SigningIdentity</key><string>$IDENTITY_NAME</string>
        <key>Team</key><string>$TEAM</string>
    </dict>
    <key>ArchiveVersion</key><integer>2</integer>
    <key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
    <key>Name</key><string>CleanMyMini</string>
    <key>SchemeName</key><string>CleanMyMini</string>
</dict></plist>
EOF
        cat >"$XC/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>method</key><string>developer-id</string>
    <key>destination</key><string>upload</string>
    <key>signingStyle</key><string>automatic</string>
    <key>teamID</key><string>$TEAM</string>
</dict></plist>
EOF
        plutil -lint "$ARCHIVE/Info.plist" "$XC/ExportOptions.plist" >/dev/null
    fi
    step "uploading to Apple's notary service through Xcode (team $TEAM)"
    run xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$XC/upload" \
        -exportOptionsPlist "$XC/ExportOptions.plist" -allowProvisioningUpdates
    step "waiting for notarisation (up to $NOTARY_TIMEOUT s; usually a few minutes)"
    printf '    $ xcodebuild -exportNotarizedApp -archivePath %q -exportPath %q   (retried every 20 s)\n' "$ARCHIVE" "$XC/notarized"
    if [[ "$DRY_RUN" == 0 ]]; then
        START=$SECONDS
        until xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$XC/notarized" >"$XC/notarized.log" 2>&1; do
            if (( SECONDS - START > NOTARY_TIMEOUT )); then
                sed 's/^/    /' "$XC/notarized.log" | tail -n 20 >&2
                die "no notarised app after $NOTARY_TIMEOUT s (rejected, or Apple is slow). Check Xcode > Window > Organizer for this archive, or retry: xcodebuild -exportNotarizedApp -archivePath $ARCHIVE -exportPath $XC/notarized"
            fi
            sleep 20
        done
        echo "    notarised after $((SECONDS - START)) s"
    fi
    run rm -rf "$APP"
    run ditto "$XC/notarized/CleanMyMini.app" "$APP"
    run xcrun stapler validate "$APP"
    run spctl -a -vv -t exec "$APP"
    run codesign --verify --deep --strict "$APP"
    if [[ "$DRY_RUN" == 0 ]]; then
        [[ -f "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" ]] ||
            die "the notarised app has no App Intents metadata"
        "$APP/Contents/Helpers/cleanmymini" --version >/dev/null || die "the command line tool does not run"
        # Same checks build-app.sh makes, now for the Developer ID signature: the daemon accepts the
        # app only with identifier com.hetge.CleanMyMini and the same team. The App Intents metadata
        # must have survived the re-sign (Shortcuts reads it from the bundle).
        # The command line tool (Contents/Helpers/cleanmymini) must keep its identifier and get the
        # same Developer ID signature with the hardened runtime.
        for pair in "$APP:com.hetge.CleanMyMini" "$APP/Contents/MacOS/CleanMyMiniDaemon:com.hetge.CleanMyMini.daemon" \
                    "$APP/Contents/Helpers/cleanmymini:com.hetge.CleanMyMini.cli"; do
            code="${pair%:*}" ident="${pair##*:}"
            info="$(codesign -dvv "$code" 2>&1)"
            grep -q "^Identifier=$ident\$" <<<"$info" || die "$code: unexpected identifier"
            grep -q "^TeamIdentifier=$TEAM\$" <<<"$info" || die "$code: unexpected team"
            grep -q '^Authority=Developer ID Application:' <<<"$info" || die "$code: not signed with Developer ID"
            grep -q 'flags=.*runtime' <<<"$info" || die "$code: no hardened runtime"
            grep -q '^Timestamp=' <<<"$info" || die "$code: no secure timestamp"
        done
    fi
fi

# --- 6. zip and checksum ---------------------------------------------------
# The .sha256 asset is exactly what `shasum -a 256 <name>.zip` prints in the zip's folder: one line,
# "<64 lowercase hex digits><two spaces><name>.zip". The app's updater (CleanUpdate ChecksumFile)
# accepts only that line for that name: keep the format.
step "packaging $ZIP"
run rm -f "$ZIP" "$SHA"
run ditto -c -k --keepParent "$APP" "$ZIP"
printf '    $ (cd %q && shasum -a 256 %q > %q)\n' "$OUT" "$NAME.zip" "$NAME.zip.sha256"
if [[ "$DRY_RUN" == 0 ]]; then
    (cd "$OUT" && shasum -a 256 "$NAME.zip" >"$NAME.zip.sha256")
    sed 's/^/    /' "$SHA"
fi

# --- 6b. Homebrew cask -------------------------------------------------------
# packaging/homebrew/cleanmymini.rb always names the latest notarised zip: its version and checksum
# are rewritten here (commit the change with the release; the cask is submitted once the repository
# is public, see docs/RELEASE-CHECKLIST.md). An -unnotarized zip never goes into the cask.
CASK="$ROOT/packaging/homebrew/cleanmymini.rb"
if [[ -f "$CASK" && "$UNNOTARIZED" == 0 ]]; then
    step "updating $CASK"
    if [[ "$DRY_RUN" == 0 ]]; then
        CASK_SHA="$(cut -d' ' -f1 "$SHA")"
        [[ "$CASK_SHA" =~ ^[0-9a-f]{64}$ ]] || die "unexpected checksum in $SHA"
        sed -i '' -E -e "s/^  version \"[^\"]*\"/  version \"$VERSION\"/" \
            -e "s/^  sha256 \"[^\"]*\"/  sha256 \"$CASK_SHA\"/" "$CASK"
        grep -q "^  version \"$VERSION\"$" "$CASK" && grep -q "^  sha256 \"$CASK_SHA\"$" "$CASK" ||
            die "could not update $CASK"
        echo "    version $VERSION, sha256 $CASK_SHA (commit this change)"
    else
        echo "    would set version $VERSION and the zip's sha256"
    fi
fi

# --- 7. release notes ------------------------------------------------------
# The body of the GitHub release, which the app shows when it offers the update (0.8): this
# version's CHANGELOG entry, then the install steps. The app shows what comes before "## Install".
changelog_entry() {
    awk -v v="$VERSION" '
        /^## / { if (found) exit; if ($2 == v) { found = 1; next } }
        found { print }
    ' "$ROOT/CHANGELOG.md"
}
ENTRY="$(changelog_entry)"
ENTRY="$(printf '%s\n' "$ENTRY" | sed -e '/[^[:space:]]/,$!d')"   # no leading blank lines ($(...) drops trailing ones)
if [[ -z "$ENTRY" ]]; then
    [[ "$PUBLISH" == 1 && "$DRY_RUN" == 0 ]] && die "CHANGELOG.md has no entry for $VERSION"
    echo "warning: CHANGELOG.md has no entry for $VERSION; the notes will only have the install steps" >&2
fi
write_notes() {
    if [[ -n "$ENTRY" ]]; then
        echo "## What's new in $VERSION"
        echo
        printf '%s\n' "$ENTRY"
        echo
    fi
    echo "## Install"
    echo
    echo "CleanMyMini $VERSION (build $BUILD) for macOS 14 or later. A copy of 0.8 or later in Applications"
    echo "offers this update by itself (Settings › Updates)."
    echo
    if [[ "$NOTARIZE" != 0 ]]; then
        cat <<EOF
1. Download \`$NAME.zip\` and unzip it.
2. Move \`CleanMyMini.app\` to \`/Applications\`.
3. Open it. It appears in the menu bar.
4. In the app, open Settings › Permissions and approve the root helper in
   System Settings › General › Login Items.
EOF
    else
        cat <<EOF
This is a **test build that is not notarised by Apple**, so macOS blocks its first launch.

1. Download \`$NAME.zip\` and unzip it.
2. Move \`CleanMyMini.app\` to \`/Applications\`.
3. Open it. macOS says it cannot verify the app; click Done (not Move to Trash).
4. Open System Settings › Privacy & Security, scroll down to the message about CleanMyMini and
   click **Open Anyway**, then confirm with your password.
   Alternatively, in Terminal: \`xattr -dr com.apple.quarantine /Applications/CleanMyMini.app\`,
   then open the app normally.
5. The app appears in the menu bar. Open Settings › Permissions in the app and approve the root
   helper in System Settings › General › Login Items.
EOF
    fi
    cat <<EOF

Check the download: \`shasum -a 256 -c $NAME.zip.sha256\` (in the folder holding both files).
EOF
}
step "release notes: $NOTES"
if [[ "$DRY_RUN" == 0 ]]; then
    write_notes >"$NOTES"
else
    write_notes | sed "s/^/    | /"
fi

# --- 8. publish ------------------------------------------------------------
GH=(gh release create "$TAG" "$ZIP" "$SHA" --repo "$REPO" --target "$(git rev-parse HEAD)"
    --title "CleanMyMini $VERSION" --notes-file "$NOTES")
[[ "$NOTARIZE" != 0 ]] || GH+=(--prerelease)

if [[ "$PUBLISH" == 1 ]]; then
    step "publishing $TAG to $REPO"
    run "${GH[@]}"
    [[ "$DRY_RUN" == 1 ]] || echo "==> released: https://github.com/$REPO/releases/tag/$TAG"
else
    step "not publishing (use --publish). It would run:"
    printf '    $'; printf ' %q' "${GH[@]}"; printf '\n'
    [[ "$DRY_RUN" == 1 ]] || echo "==> done: $ZIP"
fi
