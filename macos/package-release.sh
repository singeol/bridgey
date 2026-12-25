#!/bin/sh
set -eu

OUTPUT_DIR="${OUTPUT_DIR:-dist}"
APP_PATH=".build/release/Bridgey.app"
DMG="$OUTPUT_DIR/Bridgey-macOS.dmg"
ZIP="$OUTPUT_DIR/Bridgey-macOS.zip"

# CI supplies a path even on ad hoc builds. A file there, any signing
# setting, or an explicit requirement enables the full Developer ID path.
NOTARIZE=0
if [ "${REQUIRE_NOTARIZATION:-0}" = 1 ] || [ -f "${APPLE_API_KEY_PATH:-}" ] ||
   [ -n "${MACOS_SIGNING_IDENTITY:-}${APPLE_API_KEY_ID:-}${APPLE_API_ISSUER_ID:-}" ]; then
  case "${MACOS_SIGNING_IDENTITY:-}" in
    "Developer ID Application: "*) ;;
    *) echo "A Developer ID Application signing identity is required." >&2; exit 1 ;;
  esac
  if [ ! -s "${APPLE_API_KEY_PATH:-}" ] || [ -z "${APPLE_API_KEY_ID:-}" ] || [ -z "${APPLE_API_ISSUER_ID:-}" ]; then
    echo "Missing Apple notarization key, key ID or issuer ID." >&2
    exit 1
  fi
  NOTARIZE=1
fi

notarize() {
  xcrun notarytool submit "$1" \
    --key "$APPLE_API_KEY_PATH" \
    --key-id "$APPLE_API_KEY_ID" \
    --issuer "$APPLE_API_ISSUER_ID" \
    --wait --output-format plist > "$WORK_DIR/submission.plist"
  status=$(plutil -extract status raw -o - "$WORK_DIR/submission.plist")
  if [ "$status" != Accepted ]; then
    plutil -p "$WORK_DIR/submission.plist" >&2
    exit 1
  fi
  xcrun stapler staple "$2"
  xcrun stapler validate "$2"
}

CONFIGURATION=release ./build-app.sh
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
WORK_DIR=$(mktemp -d "${TMPDIR:-/private/tmp}/bridgey-package.XXXXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT
DMG_ROOT="$WORK_DIR/disk"
mkdir -p "$OUTPUT_DIR" "$DMG_ROOT"

if [ "$NOTARIZE" = 1 ]; then
  # The final ZIP must contain the ticket on the app itself.
  ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$WORK_DIR/submission.zip"
  notarize "$WORK_DIR/submission.zip" "$APP_PATH"
  spctl --assess --type execute --verbose=2 "$APP_PATH"
fi

ditto "$APP_PATH" "$DMG_ROOT/Bridgey.app"
ln -s /Applications "$DMG_ROOT/Applications"
hdiutil create -volname "Bridgey" -srcfolder "$DMG_ROOT" -ov -format UDZO "$DMG"
if [ "$NOTARIZE" = 1 ]; then
  codesign --force --timestamp --sign "$MACOS_SIGNING_IDENTITY" "$DMG"
  codesign --verify --strict --verbose=2 "$DMG"
  notarize "$DMG" "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi
hdiutil verify "$DMG"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP"
(
  cd "$OUTPUT_DIR"
  shasum -a 256 Bridgey-macOS.dmg Bridgey-macOS.zip > SHA256SUMS-macOS.txt
  shasum -a 256 -c SHA256SUMS-macOS.txt
)
