#!/usr/bin/env bash
# Builds "AirPods Inspector.app" from the Swift package.
#
#   ./scripts/make-app.sh            → build/AirPods Inspector.app
#
# The app is signed ad hoc ("-"), which is enough to run it on the Mac that built it.
# It is not notarized; see README.md for opening it on another Mac.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="AirPods Inspector"
EXECUTABLE="AirPodsInspector"
VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/DiagnosticsCore/Export/DiagnosticReport.swift)"
APP_DIR="build/${APP_NAME}.app"

echo "Building ${EXECUTABLE} ${VERSION} (release)…"
swift build -c release --product "${EXECUTABLE}"
BIN_DIR="$(swift build -c release --show-bin-path)"

# Overwrite in place (no deletion needed): the bundle only ever contains these files.
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp -f "${BIN_DIR}/${EXECUTABLE}" "${APP_DIR}/Contents/MacOS/${EXECUTABLE}"

cat > "${APP_DIR}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>io.github.airpods-inspector</string>
    <key>CFBundleExecutable</key><string>${EXECUTABLE}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>AirPods Inspector reads the list of paired Bluetooth devices to identify your AirPods. It never pairs, connects, disconnects or changes any device.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "${APP_DIR}"
echo "Done: ${APP_DIR}"
