#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="iDeviceActivation"
APP_BUNDLE="${SCRIPT_DIR}/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"

mkdir -p "${MACOS_DIR}"

cat > "${CONTENTS}/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>iDeviceActivationGUI</string>
  <key>CFBundleIdentifier</key>
  <string>com.zerophoenix.ideviceactivation</string>
  <key>CFBundleName</key>
  <string>iDeviceActivation</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "${CONTENTS}/PkgInfo"

echo "==> Compiling iDeviceActivationGUI.swift..."
swiftc -O -parse-as-library "${SCRIPT_DIR}/iDeviceActivationGUI.swift" -o "${MACOS_DIR}/iDeviceActivationGUI"

echo "==> Signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"

DESKTOP_APP="/Users/grey/Desktop/${APP_NAME}.app"
if [[ -d "/Users/grey/Desktop" && "${APP_BUNDLE}" != "${DESKTOP_APP}" ]]; then
  echo "==> Installing standalone bundle to ${DESKTOP_APP}..."
  rm -rf "${DESKTOP_APP}"
  ditto "${APP_BUNDLE}" "${DESKTOP_APP}"
  codesign --force --deep --sign - "${DESKTOP_APP}"
fi

echo "==> Built ${DESKTOP_APP}"
