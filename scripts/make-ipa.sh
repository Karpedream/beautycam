#!/bin/bash
# Builds build/BeautyCam.ipa without a signature, for tools that sign it with your own Apple Account,
# such as AltStore or SideStore. No Apple Developer account is needed to build it.
#   scripts/make-ipa.sh [version] [build number]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
build="$root/build/ipa"
settings=(CODE_SIGNING_ALLOWED=NO)
[ -n "${1:-}" ] && settings+=("MARKETING_VERSION=$1")
[ -n "${2:-}" ] && settings+=("CURRENT_PROJECT_VERSION=$2")

xcodebuild build -quiet -project "$root/BeautyCam.xcodeproj" -scheme BeautyCam -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$build" "${settings[@]}"

rm -rf "$build/Payload" "$root/build/BeautyCam.ipa"
mkdir -p "$build/Payload"
cp -R "$build/Build/Products/Release-iphoneos/BeautyCam.app" "$build/Payload/"
(cd "$build" && zip -qry "$root/build/BeautyCam.ipa" Payload)
echo "Created build/BeautyCam.ipa"
