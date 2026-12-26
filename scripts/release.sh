#!/bin/bash
# Makes the download: signed, checked by Apple (notarized) and packed as a disk image. Setting up: docs/design.md, "Releasing".
#   scripts/release.sh            builds build/Local-Note-Taker-<version>.dmg, its checksum and a Homebrew cask
#   scripts/release.sh publish    puts them on the GitHub release v<version>
#   scripts/release.sh try        packs an unsigned build under another name, to test the packing
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "${GITHUB_ACTIONS:+::error::}✗ $1" >&2; exit 1; }
MODE="${1:-make}"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
[ "${GITHUB_REF_TYPE:-}" != tag ] || [ "$GITHUB_REF_NAME" = "v$VERSION" ] || fail "The tag is $GITHUB_REF_NAME, but Resources/Info.plist says $VERSION."
APP="build/Local Note Taker.app"
NAME="Local-Note-Taker-$VERSION"
DMG="build/$NAME.dmg"
CASK=build/local-note-taker.rb

pack() { # <disk image>
    rm -rf build/dmg "$1"
    mkdir -p build/dmg
    cp -R "$APP" build/dmg/
    ln -s /Applications build/dmg/Applications
    hdiutil create -quiet -volname "Local Note Taker" -srcfolder build/dmg -fs HFS+ -format UDZO "$1"
    rm -rf build/dmg
}

describe() { # <disk image>: the checksum and the cask
    SUM=$(shasum -a 256 "$1" | cut -d' ' -f1)
    echo "$SUM  $(basename "$1")" > "$1.sha256"
    cat > "$CASK" <<CASK
cask "local-note-taker" do
  version "$VERSION"
  sha256 "$SUM"

  url "https://github.com/ccomkhj/local-note-taker/releases/download/v#{version}/Local-Note-Taker-#{version}.dmg"
  name "Local Note Taker"
  desc "Writes down calls and meetings, with who said what"
  homepage "https://github.com/ccomkhj/local-note-taker"

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Local Note Taker.app"

  uninstall quit: "com.localnotetaker.app"

  # Only what can be downloaded or set again: notes and voices stay.
  zap trash: [
    "~/Library/Application Support/Local Note Taker/Models",
    "~/Library/Preferences/com.localnotetaker.app.plist",
  ]
end
CASK
}

case "$MODE" in
try)
    SIGN_IDENTITY=- scripts/build-app.sh
    DMG="build/$NAME-unsigned.dmg"
    pack "$DMG"
    describe "$DMG"
    echo "Packed $DMG. It's unsigned: for testing only."
    exit ;;
publish)
    [ -f "$DMG" ] && [ -f "$DMG.sha256" ] || fail "There is no $DMG yet. Run scripts/release.sh first."
    codesign --verify --strict -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13]' "$DMG" && xcrun stapler validate -q "$DMG" ||
        fail "$DMG isn't signed and notarized, so it isn't published."
    (cd build && shasum -a 256 -c "$NAME.dmg.sha256")
    if gh release view "v$VERSION" >/dev/null 2>&1; then
        gh release upload "v$VERSION" "$DMG" "$DMG.sha256" --clobber
    else
        gh release create "v$VERSION" "$DMG" "$DMG.sha256" --verify-tag --title "$VERSION" --generate-notes
    fi
    exit ;;
make) ;;
*) fail "Unknown: $MODE. Use nothing, publish or try." ;;
esac

MISSING=()
for v in DEVELOPER_ID_CERTIFICATE DEVELOPER_ID_PASSWORD NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER; do [ -n "${!v:-}" ] || MISSING+=("$v"); done
[ ${#MISSING[@]} = 0 ] || fail "Nothing was built, because these secrets are missing: ${MISSING[*]}. docs/design.md, \"Releasing\", says where they come from."

# The certificate goes into a keychain of its own, which is gone afterwards, whatever happens.
T=$(mktemp -d)
KEYCHAIN="$T/release.keychain-db"
trap 'security delete-keychain "$KEYCHAIN" 2>/dev/null || true; rm -rf "$T"' EXIT
trap 'exit 1' INT TERM
base64 -d <<< "$DEVELOPER_ID_CERTIFICATE" > "$T/certificate.p12" || fail "DEVELOPER_ID_CERTIFICATE isn't valid base64."
base64 -d <<< "$NOTARY_KEY" > "$T/notary.p8" || fail "NOTARY_KEY isn't valid base64."
LOCK=$(uuidgen)
export -n DEVELOPER_ID_CERTIFICATE DEVELOPER_ID_PASSWORD NOTARY_KEY # none of the build's business
security create-keychain -p "$LOCK" "$KEYCHAIN"
security set-keychain-settings -lut 7200 "$KEYCHAIN"
security unlock-keychain -p "$LOCK" "$KEYCHAIN"
security import "$T/certificate.p12" -k "$KEYCHAIN" -f pkcs12 -P "$DEVELOPER_ID_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$LOCK" "$KEYCHAIN" >/dev/null
KEYCHAINS=()
while IFS= read -r k; do KEYCHAINS+=("$k"); done < <(security list-keychains -d user | sed 's/^ *"//; s/"$//')
security list-keychains -d user -s "$KEYCHAIN" ${KEYCHAINS[@]+"${KEYCHAINS[@]}"} # deleting it takes it off this list again
SIGN_IDENTITY=$(security find-identity -p codesigning "$KEYCHAIN" | awk '/Developer ID Application/ { print $2; exit }')
[ -n "$SIGN_IDENTITY" ] || fail "DEVELOPER_ID_CERTIFICATE holds no \"Developer ID Application\" certificate with its private key."
export SIGN_IDENTITY

notarize() { # <file to send> <what gets the ticket>
    echo "Apple is checking $(basename "$1")…"
    KEY=(--key "$T/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
    xcrun notarytool submit "$1" "${KEY[@]}" --wait --timeout 45m --output-format json > "$T/answer.json" || true
    if [ "$(plutil -extract status raw "$T/answer.json" 2>/dev/null)" != Accepted ]; then
        cat "$T/answer.json" >&2
        ID=$(plutil -extract id raw "$T/answer.json" 2>/dev/null) && xcrun notarytool log "$ID" "${KEY[@]}" >&2 || true
        fail "Apple didn't accept $(basename "$1")."
    fi
    xcrun stapler staple -q "$2"
}

rm -f build/Local-Note-Taker-*.dmg*
SIGN_OPTIONS=--timestamp scripts/build-app.sh
codesign --verify --deep --strict "$APP"
# Twice, so that the app also opens without a connection once it's out of the disk image.
ditto -c -k --keepParent "$APP" "$T/app.zip"
notarize "$T/app.zip" "$APP"
pack "$DMG"
codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"
notarize "$DMG" "$DMG"
describe "$DMG"
echo "Built $DMG. For the Homebrew tap, Casks/local-note-taker.rb:"
cat "$CASK"
