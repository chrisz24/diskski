#!/bin/bash
# Signs an app bundle and the Sparkle.framework inside it.
#
#   ./scripts/sign-app.sh dist/Diskski.app --force --sign "Developer ID Application: …" …
#
# Everything after the bundle is passed to codesign. Nested code is signed inside-out, never with
# --deep: Sparkle's helpers, then the framework, then the app — each signature seals the ones below.
set -euo pipefail

APP="$1"; shift
FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
CURRENT="$FRAMEWORK/Versions/Current"

for nested in "$CURRENT/XPCServices/Installer.xpc" "$CURRENT/Autoupdate" "$CURRENT/Updater.app"; do
  if [ -e "$nested" ]; then codesign "$@" "$nested"; fi
done
# This one ships with entitlements of its own.
if [ -e "$CURRENT/XPCServices/Downloader.xpc" ]; then
  codesign "$@" --preserve-metadata=entitlements "$CURRENT/XPCServices/Downloader.xpc"
fi
codesign "$@" "$FRAMEWORK"
# Only the app itself gets the entitlements; Sparkle's helpers use their own signing metadata.
codesign "$@" --entitlements "$(dirname "$0")/../Resources/Diskski.entitlements" "$APP"
