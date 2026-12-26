#!/bin/bash
# Makes a signed build/export/BeautyCam.ipa for App Store Connect (TestFlight and the App Store).
# Needs a paid Apple Developer Program team in Config/Local.xcconfig, signed in to Xcode.
#   scripts/archive.sh [build number]    Use a new number for every upload.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
archive="$root/build/BeautyCam.xcarchive"
options="$root/build/ExportOptions.plist"
team="$(cat "$root"/Config/{App,Local}.xcconfig 2>/dev/null | sed -n 's/^APP_TEAM_ID *= *//p' | tail -1)"
[ -n "$team" ] || { echo "Set APP_TEAM_ID in Config/Local.xcconfig first." >&2; exit 1; }
settings=()
[ -n "${1:-}" ] && settings+=("CURRENT_PROJECT_VERSION=$1")

rm -rf "$archive" "$root/build/export"
xcodebuild archive -quiet -project "$root/BeautyCam.xcodeproj" -scheme BeautyCam -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" -allowProvisioningUpdates ${settings[@]+"${settings[@]}"}

rm -f "$options"
plutil -create xml1 "$options"
plutil -insert method -string app-store-connect "$options"
plutil -insert teamID -string "$team" "$options"
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$root/build/export" \
  -exportOptionsPlist "$options" -allowProvisioningUpdates
echo "Upload build/export/BeautyCam.ipa with Apple's Transporter app."
