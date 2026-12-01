#!/bin/bash
# Build archive + export .ipa + upload to TestFlight via App Store Connect API.
#
# Requires env:
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
set -euo pipefail

cd "$(dirname "$0")/.."

ROOT="$PWD"
BUILD_DIR="/tmp/Mangaki-build"
ARCHIVE_PATH="$BUILD_DIR/Mangaki.xcarchive"
EXPORT_PATH="$BUILD_DIR/export"
IPA_PATH="$EXPORT_PATH/Mangaki.ipa"

: "${ASC_KEY_ID:?ASC_KEY_ID required}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID required}"
: "${ASC_KEY_PATH:?ASC_KEY_PATH required}"

echo "==> Cleaning previous build"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

echo "==> Regenerating Xcode project"
xcodegen generate

echo "==> Archiving"
xcodebuild archive \
    -project Mangaki.xcodeproj \
    -scheme Mangaki \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -archivePath "$ARCHIVE_PATH" \
    -allowProvisioningUpdates \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
    -authenticationKeyPath "$ASC_KEY_PATH" \
    DEVELOPMENT_TEAM=8LNR79SMU8 \
    CODE_SIGN_STYLE=Automatic

echo "==> Exporting .ipa"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$EXPORT_PATH" \
    -exportOptionsPlist "$ROOT/scripts/ExportOptions.plist" \
    -allowProvisioningUpdates \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
    -authenticationKeyPath "$ASC_KEY_PATH"

echo "==> Uploading to TestFlight"
xcrun altool --upload-app \
    --type ios \
    --file "$IPA_PATH" \
    --apiKey "$ASC_KEY_ID" \
    --apiIssuer "$ASC_ISSUER_ID"

echo "==> Done. Build should appear in TestFlight in 5–15 min."
