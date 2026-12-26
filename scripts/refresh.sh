#!/bin/bash
# Renews the free 7-day signing and reinstalls the app on your iPhone, keeping its settings.
#
#   scripts/refresh.sh            renew now
#   scripts/refresh.sh --if-due   renew only when 3 days or fewer remain (used by the daily check)
#   scripts/refresh.sh --status   show how long the installed copy has left
#
# The iPhone's name or identifier goes in Config/refresh.local, for example: DEVICE="My iPhone"
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
# Local.xcconfig, if there is one, overrides App.xcconfig.
setting() { cat "$root"/Config/{App,Local}.xcconfig 2>/dev/null | sed -n "s/^$1 *= *//p" | tail -1; }
bundle_id="$(setting APP_BUNDLE_ID)"
team="$(setting APP_TEAM_ID)"
name="$(setting APP_DISPLAY_NAME)"

state="$HOME/Library/Application Support/BeautyCamRefresh"
expiry_file="$state/$bundle_id.expiry"
log="$state/refresh.log"
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
backup="$state/old-profiles"
due_days=3
mkdir -p "$state"

fail() {
  echo "Failed: $1" >&2
  echo "$(date '+%F %T') failed: $1" >>"$state/history.log"
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title (item 2 of argv)' -e 'end run' \
    "$1" "$name wasn't renewed" >/dev/null 2>&1
  exit 1
}

profile_value() { security cms -D -i "$1" 2>/dev/null | plutil -extract "$2" raw -o - - 2>/dev/null; }
to_epoch() { date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null; }

expiry="$(cat "$expiry_file" 2>/dev/null || echo 0)"
remaining=$((expiry - $(date +%s)))

case "${1:-}" in
  --status)
    if [ "$expiry" = 0 ]; then echo "Not installed by this script yet."
    elif [ "$remaining" -le 0 ]; then echo "Expired on $(date -r "$expiry"). Run scripts/refresh.sh."
    else echo "Works until $(date -r "$expiry") ($((remaining / 86400)) days left)."; fi
    exit 0 ;;
  --if-due) [ "$remaining" -gt $((due_days * 86400)) ] && exit 0 ;;
  "") ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac

[ -n "$team" ] || fail "Set APP_TEAM_ID in Config/Local.xcconfig first. See README.md."
DEVICE=""
[ -f "$root/Config/refresh.local" ] && . "$root/Config/refresh.local"
[ -n "$DEVICE" ] || fail "Set DEVICE in Config/refresh.local first."

lock="$state/lock"
if ! mkdir "$lock" 2>/dev/null; then
  # Left behind by a run that was cut off?
  [ -n "$(find "$lock" -maxdepth 0 -mmin +60 2>/dev/null)" ] || fail "Another renewal is already running."
fi

# Only this app's profiles, signed by this team, are ever moved.
restore_profiles() {
  [ -d "$backup" ] && find "$backup" -name '*.mobileprovision' -exec mv -n {} "$profiles/" \;
  rm -rf "$backup"
}
trap 'restore_profiles; rmdir "$lock" 2>/dev/null' EXIT

: >"$log"
# Unlike "info details", which can answer from saved data, this needs the iPhone itself.
xcrun devicectl device info lockState --device "$DEVICE" --timeout 40 >>"$log" 2>&1 \
  || fail "Can't reach $DEVICE. Unlock it on the same Wi-Fi as this Mac, or connect it by cable."

# Personal.xcassets can hold an icon for each iOS version, such as AppIcon26. Otherwise use the usual one.
details="$state/device.json"
rm -f "$details"
xcrun devicectl device info details --device "$DEVICE" --timeout 40 --json-output "$details" >>"$log" 2>&1
ios="$(plutil -extract result.deviceProperties.osVersionNumber raw -o - "$details" 2>/dev/null)" || ios=""
icon="AppIcon${ios%%.*}"
[ -n "$ios" ] && [ -d "$root/BeautyCam/Personal.xcassets/$icon.appiconset" ] || icon="$(setting APP_ICON_NAME)"

# Xcode keeps using a profile until it expires, so set it aside to get a full new one.
if [ -d "$profiles" ]; then
  mkdir -p "$backup"
  while IFS= read -r -d '' file; do
    app_id="$(profile_value "$file" 'Entitlements.application-identifier')"
    case "$app_id" in
      "$team.$bundle_id" | "$team.$bundle_id".*) mv "$file" "$backup/" ;;
    esac
  done < <(find "$profiles" -name '*.mobileprovision' -print0)
fi

echo "Building with $icon for iOS ${ios:-(unknown version)}…"
build="$root/build/refresh"
build_app() {
  xcodebuild -project "$root/BeautyCam.xcodeproj" -scheme BeautyCam -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$build" -allowProvisioningUpdates APP_ICON_NAME=$icon build >>"$log" 2>&1
}
# While Xcode makes new profiles for the app and its two extensions, it can replace one it is about
# to use and stop with a missing file. The new profiles are in place by then, so build again.
for attempt in 1 2 3; do
  start=$(($(wc -l <"$log") + 1))
  build_app && break
  problem="$(tail -n +"$start" "$log" | grep -m1 -oE 'error: .*' || true)"
  case "$problem" in
    *"cannot be found"*.mobileprovision*) [ "$attempt" -lt 3 ] && continue ;;
  esac
  fail "$(echo "$problem" | cut -c8-180). See $log"
done

app="$build/Build/Products/Release-iphoneos/BeautyCam.app"
new_expiry="$(to_epoch "$(profile_value "$app/embedded.mobileprovision" ExpirationDate)")"
[ -n "$new_expiry" ] || fail "The new build has no readable expiry date. See $log"

echo "Installing…"
xcrun devicectl device install app --device "$DEVICE" --timeout 300 "$app" >>"$log" 2>&1 \
  || fail "Couldn't install on $DEVICE. Unlock it and try again. See $log"

rm -rf "$backup"
echo "$new_expiry" >"$expiry_file"
echo "$(date '+%F %T') renewed until $(date -r "$new_expiry" '+%F %T')" >>"$state/history.log"
echo "Done. $name works until $(date -r "$new_expiry")."
