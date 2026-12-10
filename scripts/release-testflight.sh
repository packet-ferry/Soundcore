#!/usr/bin/env bash
# Build an iOS App Store IPA and upload it to TestFlight.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXPORT_PLIST="${ROOT}/ios/ExportOptions.plist"
IPA_DIR="${ROOT}/build/ios/ipa"

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "$1 not found in PATH"
}

require_command flutter
require_command xcrun
[[ -f "$EXPORT_PLIST" ]] || die "ExportOptions.plist not found: $EXPORT_PLIST"

cd "$ROOT"

printf '==> Fetching Flutter packages\n'
flutter pub get

printf '==> Building Release IPA for TestFlight\n'
flutter build ipa --release --export-options-plist="$EXPORT_PLIST"

IPA_PATH="$(find "$IPA_DIR" -maxdepth 1 -name '*.ipa' | head -n 1)"
[[ -n "$IPA_PATH" && -f "$IPA_PATH" ]] || die "No .ipa found in $IPA_DIR"
printf '==> Built IPA: %s\n' "$IPA_PATH"

if [[ -n "${ASC_API_KEY_ID:-}" && -n "${ASC_API_ISSUER_ID:-}" ]]; then
  printf '==> Uploading to TestFlight using App Store Connect API Key (%s)\n' "$ASC_API_KEY_ID"
  xcrun altool --upload-app \
    -t ios \
    -f "$IPA_PATH" \
    --apiKey "$ASC_API_KEY_ID" \
    --apiIssuer "$ASC_API_ISSUER_ID"
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
  printf '==> Uploading to TestFlight using Apple ID (%s)\n' "$APPLE_ID"
  xcrun altool --upload-app \
    -t ios \
    -f "$IPA_PATH" \
    -u "$APPLE_ID" \
    -p "$APPLE_APP_PASSWORD"
else
  printf '==> Skipping upload: set ASC_API_KEY_ID + ASC_API_ISSUER_ID (or APPLE_ID + APPLE_APP_PASSWORD) to upload.\n'
  exit 2
fi

printf '==> Upload to TestFlight completed!\n'
