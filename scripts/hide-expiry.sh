#!/bin/bash
# Build phase. Archives are for TestFlight and the App Store, where the 7-day limit of free signing
# doesn't apply, so this removes "This Copy of the App" from their page in the Settings app.
set -euo pipefail
[ "${ACTION:-}" = install ] || exit 0

plist="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Settings.bundle/Root.plist"
count="$(plutil -extract PreferenceSpecifiers raw -o - "$plist")"
for ((i = count - 1; i >= 0; i--)); do
  item="PreferenceSpecifiers.$i"
  key="$(plutil -extract "$item.Key" raw -o - "$plist" 2>/dev/null)" || key=""
  title="$(plutil -extract "$item.Title" raw -o - "$plist" 2>/dev/null)" || title=""
  case "$key$title" in
    expiry* | "This Copy of the App") plutil -remove "$item" "$plist" ;;
  esac
done
