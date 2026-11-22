#!/bin/zsh
# Builds RayNeoPin.app next to this script, or updates the copy in Applications with --install.
#
# Uses ad-hoc signing by default. Set SIGN_ID to use an existing local signing identity.
set -euo pipefail
cd "${0:A:h}"

usage() {
  echo "Usage: ./build.sh [--install]"
  echo "  --install  Build and replace RayNeoPin.app in Applications."
}

if (( $# > 1 )); then usage >&2; exit 2; fi
case "${1:-}" in
  "") app_dir=$PWD; action=Built ;;
  --install) app_dir=${RAYNEOPIN_APPLICATIONS_DIR:-/Applications}; action=Installed ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

BUNDLE=RayNeoPin.app
BUNDLE_ID=local.rayneopin
REVISION=$(git rev-parse --short HEAD 2>/dev/null || echo dev)
if [[ ! -d "$app_dir" || ! -w "$app_dir" ]]; then
  echo "Cannot write to $app_dir." >&2
  exit 1
fi
destination="${app_dir:A}/$BUNDLE"

check_destination() {
  if [[ -L "$destination" || ( -e "$destination" && ! -d "$destination" ) ]]; then
    echo "Cannot replace $destination: it is not a regular app folder." >&2
    exit 1
  fi
  if [[ -d "$destination" ]]; then
    local identifier
    identifier=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist" 2>/dev/null) || identifier=
    if [[ "$identifier" != "$BUNDLE_ID" ]]; then
      echo "Cannot replace $destination: it is not this RayNeoPin app." >&2
      exit 1
    fi
  fi
  local processes
  if ! processes=$(/bin/ps -axww -o comm=); then
    echo "Cannot check whether RayNeoPin is running." >&2
    exit 1
  fi
  if /usr/bin/awk -v executable="$destination/Contents/MacOS/RayNeoPin" '
    { sub(/^[[:space:]]+/, "") }
    $0 == executable { running = 1 }
    END { exit !running }
  ' <<< "$processes"; then
    echo "Quit RayNeoPin before updating $destination." >&2
    exit 1
  fi
}
check_destination

# Stage on the destination volume so installing can be one atomic rename.
stage=$(/usr/bin/mktemp -d "${destination:h}/.rayneopin-build.XXXXXXXX")
trap '/bin/rm -rf -- "$stage"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
APP="$stage/$BUNDLE"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
/bin/cp -R Assets/Environments "$APP/Contents/Resources/"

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

/usr/bin/codesign --force --sign "${SIGN_ID:--}" --timestamp=none --identifier "$BUNDLE_ID" "$APP"
/usr/bin/codesign --verify --strict "$APP"

check_destination
if [[ -d "$destination" ]] && /usr/bin/diff -qr "$APP" "$destination" >/dev/null 2>&1 &&
   /usr/bin/codesign --verify --strict "$destination"; then
  echo "Already current: $destination ($REVISION)"
  exit 0
fi

mode=create
if [[ -d "$destination" ]]; then mode=replace; fi
/usr/bin/swift -e '
import Darwin
let args = CommandLine.arguments
let flags = args[3] == "replace" ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL)
if renamex_np(args[1], args[2], flags) != 0 {
    perror("Installing RayNeoPin")
    exit(EXIT_FAILURE)
}
' "$APP" "$destination" "$mode"
echo "$action $destination ($REVISION)"
