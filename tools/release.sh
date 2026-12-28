#!/bin/bash
# Builds a distributable zip of CleanMyMini.app and, with --publish, a GitHub release.
#
#   tools/release.sh                      build build/release/CleanMyMini-<version>[-unnotarized].zip (+ .sha256)
#   tools/release.sh --version 0.2.0      set CFBundleShortVersionString first (--build N sets CFBundleVersion)
#   tools/release.sh --publish            also create the GitHub release v<version>
#   tools/release.sh --dry-run            print every step; build and publish nothing
#
# Env: SIGN_IDENTITY   signing identity (name or SHA-1); default: a "Developer ID Application"
#                      identity, else "Apple Development" (passed on to tools/build-app.sh).
#      NOTARY_PROFILE  notarytool keychain profile (default: cleanmymini-notary).
# Notarised only with a Developer ID identity and that profile; otherwise the zip is named
# -unnotarized and the release is a pre-release. See docs/DEVELOPMENT.md > Releasing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

PLIST="$ROOT/Resources/Info.plist"
APP="$ROOT/build/CleanMyMini.app"
OUT="$ROOT/build/release"
NOTARY_PROFILE="${NOTARY_PROFILE:-cleanmymini-notary}"
PLISTBUDDY=/usr/libexec/PlistBuddy

NEW_VERSION="" NEW_BUILD="" PUBLISH=0 DRY_RUN=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) NEW_VERSION="${2:?--version needs a value}"; shift ;;
        --build) NEW_BUILD="${2:?--build needs a value}"; shift ;;
        --publish) PUBLISH=1 ;;
        --dry-run) DRY_RUN=1 ;;
        -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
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
    [[ -z "$(git status --porcelain)" ]] || die "the working tree has uncommitted changes"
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

NOTARIZE=0
if [[ "$DEVELOPER_ID" == 1 && "$HAVE_PROFILE" == 1 ]]; then
    NOTARIZE=1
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
    echo "    notarisation:     yes (keychain profile $NOTARY_PROFILE)"
else
    echo "warning: this build will NOT be notarised:" >&2
    [[ "$DEVELOPER_ID" == 1 ]] || echo "         - the identity is not a \"Developer ID Application\" certificate" >&2
    [[ "$HAVE_PROFILE" == 1 ]] || echo "         - no notarytool keychain profile \"$NOTARY_PROFILE\" (xcrun notarytool store-credentials)" >&2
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
        for code in "$APP" "$APP/Contents/MacOS/CleanMyMiniDaemon"; do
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
fi

# --- 6. zip and checksum ---------------------------------------------------
step "packaging $ZIP"
run rm -f "$ZIP" "$SHA"
run ditto -c -k --keepParent "$APP" "$ZIP"
printf '    $ (cd %q && shasum -a 256 %q > %q)\n' "$OUT" "$NAME.zip" "$NAME.zip.sha256"
if [[ "$DRY_RUN" == 0 ]]; then
    (cd "$OUT" && shasum -a 256 "$NAME.zip" >"$NAME.zip.sha256")
    sed 's/^/    /' "$SHA"
fi

# --- 7. release notes ------------------------------------------------------
write_notes() {
    echo "CleanMyMini $VERSION (build $BUILD) for macOS 14 or later."
    echo
    echo "## Install"
    echo
    if [[ "$NOTARIZE" == 1 ]]; then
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
fi

# --- 8. publish ------------------------------------------------------------
GH=(gh release create "$TAG" "$ZIP" "$SHA" --repo "$REPO" --target "$(git rev-parse HEAD)"
    --title "CleanMyMini $VERSION" --notes-file "$NOTES" --generate-notes)
[[ "$NOTARIZE" == 1 ]] || GH+=(--prerelease)

if [[ "$PUBLISH" == 1 ]]; then
    step "publishing $TAG to $REPO"
    run "${GH[@]}"
    [[ "$DRY_RUN" == 1 ]] || echo "==> released: https://github.com/$REPO/releases/tag/$TAG"
else
    step "not publishing (use --publish). It would run:"
    printf '    $'; printf ' %q' "${GH[@]}"; printf '\n'
    [[ "$DRY_RUN" == 1 ]] || echo "==> done: $ZIP"
fi
