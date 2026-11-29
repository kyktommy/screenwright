#!/bin/bash
# Release build: archive Release, sign, notarize + staple, package as .zip and
# .dmg under build/release/.
#
# Usage: scripts/release.sh <version> [build-number]
#   version       marketing version, e.g. 1.2.0 (a leading "v" is stripped)
#   build-number  CFBundleVersion; defaults to the git commit count
#
# Env (optional):
#   SIGN_IDENTITY        codesign identity. Default: the first "Developer ID
#                        Application" in the keychain, else the first "Apple
#                        Development" one (runs on this Mac only, not
#                        distributable). Never ad hoc by default: TCC binds the
#                        Screen Recording grant to the signing identity, and an
#                        ad hoc build can't satisfy it — the toggle in System
#                        Settings turns on but the app stays denied. Pass
#                        SIGN_IDENTITY=- to force ad hoc anyway.
#   APPLE_API_KEY_PATH   App Store Connect API key (.p8). With the two below,
#   APPLE_API_KEY_ID     enables notarization; otherwise it's skipped.
#   APPLE_API_ISSUER_ID
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [build-number]}"
VERSION="${VERSION#v}"
BUILD="${2:-$(git rev-list --count HEAD)}"
OUT="build/release"
ARCHIVE="$OUT/screenwright.xcarchive"
APP="$ARCHIVE/Products/Applications/screenwright.app"
NAME="Screenwright-$VERSION"

IDENTITIES="$(security find-identity -v -p codesigning)"
SIGN_IDENTITY="${SIGN_IDENTITY:-$(awk -F'"' '/Developer ID Application/{print $2; exit}' <<<"$IDENTITIES")}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(awk -F'"' '/Apple Development/{print $2; exit}' <<<"$IDENTITIES")"
    [[ -n "$SIGN_IDENTITY" ]] || { echo "error: no codesigning identity found (ad hoc breaks the Screen Recording grant; pass SIGN_IDENTITY=- to force it)" >&2; exit 1; }
    echo "warning: no Developer ID Application identity — signing with \"$SIGN_IDENTITY\" (this Mac only, not distributable)" >&2
fi
NOTARIZE=0
if [[ "$SIGN_IDENTITY" == *"Developer ID Application"* && -n "${APPLE_API_KEY_PATH:-}" ]]; then
    NOTARIZE=1
elif [[ "$SIGN_IDENTITY" == *"Developer ID Application"* ]]; then
    echo "warning: APPLE_API_KEY_* not set — skipping notarization" >&2
fi

# Submit $1 to the notary service, then staple the ticket onto $2.
notarize() {
    local result
    result="$(xcrun notarytool submit "$1" --wait \
        --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID")"
    echo "$result"
    if ! grep -q "status: Accepted" <<<"$result"; then
        xcrun notarytool log "$(awk '/id:/{print $2; exit}' <<<"$result")" \
            --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID"
        exit 1
    fi
    xcrun stapler staple "$2"
}

rm -rf "$OUT" && mkdir -p "$OUT"

echo "Archiving $NAME ($BUILD), signing as: $SIGN_IDENTITY"
SIGN_FLAGS=""
[[ "$SIGN_IDENTITY" != "-" ]] && SIGN_FLAGS="--timestamp"
xcodebuild -quiet -scheme screenwright -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" archive \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
    OTHER_CODE_SIGN_FLAGS="$SIGN_FLAGS"
codesign --verify --deep --strict "$APP"

# Zip (ditto preserves bundle metadata); notarize the app through it, re-zip
# once stapled so the distributed zip carries the ticket.
ditto -c -k --keepParent "$APP" "$OUT/$NAME.zip"
if (( NOTARIZE )); then
    notarize "$OUT/$NAME.zip" "$APP"
    ditto -c -k --keepParent "$APP" "$OUT/$NAME.zip"
fi

STAGE="$OUT/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/screenwright.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "K1 Screenwright" -srcfolder "$STAGE" -ov -format UDZO "$OUT/$NAME.dmg"
rm -rf "$STAGE"
(( NOTARIZE )) && notarize "$OUT/$NAME.dmg" "$OUT/$NAME.dmg"

echo
echo "Release artifacts:"
ls -lh "$OUT/$NAME".{zip,dmg}
