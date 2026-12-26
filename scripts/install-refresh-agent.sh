#!/bin/bash
# Checks daily whether the app needs renewing. Remove with: scripts/install-refresh-agent.sh --uninstall
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
label="$(cat "$root"/Config/{App,Local}.xcconfig 2>/dev/null | sed -n 's/^APP_BUNDLE_ID *= *//p' | tail -1).refresh"
plist="$HOME/Library/LaunchAgents/$label.plist"

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$plist"
  echo "Automatic renewal removed."
  exit 0
fi

mkdir -p "$(dirname "$plist")"
rm -f "$plist"
plutil -create xml1 "$plist"
plutil -insert Label -string "$label" "$plist"
plutil -insert ProgramArguments -json '["/bin/bash"]' "$plist"
plutil -insert ProgramArguments.1 -string "$root/scripts/refresh.sh" "$plist"
plutil -insert ProgramArguments.2 -string "--if-due" "$plist"
# If the Mac is asleep at this time, macOS runs it on wake.
plutil -insert StartCalendarInterval -json '{"Hour": 20, "Minute": 0}' "$plist"
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "Automatic renewal is on: checked daily at 20:00."
