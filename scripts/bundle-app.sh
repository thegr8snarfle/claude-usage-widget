#!/usr/bin/env bash
# Build a release binary and wrap it in a proper .app bundle so it can be
# launched from Finder / added to Login Items and behaves as a menu-bar utility
# (no Dock icon).
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="ClaudeUsageWidget"
DIST="dist"
APP="${DIST}/${APP_NAME}.app"

echo "-> Building release binary..."
swift build -c release

echo "-> Assembling ${APP}..."
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp ".build/release/${APP_NAME}" "${APP}/Contents/MacOS/${APP_NAME}"

# App icon — generate on demand, then drop it in Resources.
if [ ! -f "assets/AppIcon.icns" ]; then
  echo "-> Generating app icon..."
  ./scripts/make-icon.sh
fi
cp "assets/AppIcon.icns" "${APP}/Contents/Resources/AppIcon.icns"

cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Claude Usage</string>
    <key>CFBundleDisplayName</key>
    <string>Claude Usage</string>
    <key>CFBundleIdentifier</key>
    <string>dev.local.claude-usage-widget</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Ad-hoc code signature. UNUserNotificationCenter refuses to deliver from a fully
# unsigned app ("Notifications are not allowed"); an ad-hoc signature (`-`) gives the
# bundle a stable identity and is enough for local notifications (no notarization).
echo "-> Ad-hoc signing (for notifications)..."
codesign --force --sign - "${APP}"

echo "Built ${APP}"
echo "Run it:  open \"${APP}\""
