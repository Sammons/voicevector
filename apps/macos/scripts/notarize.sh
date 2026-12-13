#!/bin/bash
# Notarizes and staples build/VoiceVector.app (requires Developer ID signing).
# One-time setup, with an App Store Connect API key (no expiry — app-specific
# passwords die on an Apple ID password change and then 401 the next release):
#   App Store Connect → Users and Access → Integrations → App Store Connect API
#   → Team Keys → generate a key with the Developer role, download AuthKey_<KEYID>.p8
#   xcrun notarytool store-credentials vv-notary \
#     --key <path>/AuthKey_<KEYID>.p8 --key-id <KEYID> --issuer <ISSUER-UUID>
# CI uses the same key via NOTARY_KEY_P8 / NOTARY_KEY_ID / NOTARY_ISSUER_ID.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/VoiceVector.app"
ZIP="build/VoiceVector-notarize.zip"

[ -d "$APP" ] || { echo "Build first: make app (with VV_SIGN_ID='Developer ID Application: …')"; exit 1; }
SIGN_INFO=$(codesign -dvv "$APP" 2>&1)
case "$SIGN_INFO" in
    *"Authority=Developer ID"*) ;;
    *) echo "App is not Developer ID signed — notarization requires it."; exit 1 ;;
esac

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "› submitting to Apple notary service (waits for verdict)…"
xcrun notarytool submit "$ZIP" --keychain-profile vv-notary --wait
echo "› stapling ticket"
xcrun stapler staple "$APP"
spctl -a -vv "$APP"
echo "✓ notarized & stapled"
