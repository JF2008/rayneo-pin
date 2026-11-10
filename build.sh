#!/bin/zsh
# Builds RayNeoPin.app next to this script.
#
# Uses ad-hoc signing by default. Set SIGN_ID to use an existing local signing identity.
set -euo pipefail
cd "${0:A:h}"

APP=RayNeoPin.app
BUNDLE_ID=local.rayneopin
REVISION=$(git rev-parse --short HEAD 2>/dev/null || echo dev)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>RayNeoPin</string>
  <key>CFBundleExecutable</key><string>RayNeoPin</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.4</string>
  <key>CFBundleVersion</key><string>$REVISION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>RayNeoPin connects the AirPods you pick so they can be used for head tracking.</string>
  <key>NSCameraUsageDescription</key><string>Optional: RayNeoPin can watch which way your face points to keep the pinned screen from drifting. Nothing is recorded or sent anywhere.</string>
  <key>NSMotionUsageDescription</key><string>RayNeoPin uses your AirPods head tracking as a second reference to keep the pinned screen from drifting.</string>
</dict>
</plist>
PLIST
echo "$REVISION" > "$APP/Contents/Resources/revision"

swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 -import-objc-header Sources/CGVirtualDisplay.h \
  Sources/*.swift -o "$APP/Contents/MacOS/RayNeoPin"

codesign --force --sign "${SIGN_ID:--}" --timestamp=none --identifier "$BUNDLE_ID" "$APP"
echo "Built $PWD/$APP ($REVISION)"
