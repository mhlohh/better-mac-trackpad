#!/usr/bin/env bash
set -euo pipefail

APP_NAME="BetterMacTrackpad"
BUNDLE_ID="com.mhlohh.BetterMacTrackpad"
VERSION="${APP_VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
ARCH="${BUILD_ARCH:-arm64}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "Building ${APP_NAME} (${ARCH}, release)..."
swift build --package-path "${ROOT_DIR}" -c release --arch "${ARCH}"

BIN_PATH="$(swift build --package-path "${ROOT_DIR}" -c release --arch "${ARCH}" --show-bin-path)/${APP_NAME}"
if [[ ! -x "${BIN_PATH}" ]]; then
    echo "Error: compiled binary not found at ${BIN_PATH}" >&2
    exit 1
fi

echo "Assembling app bundle at ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

# Copy SwiftPM resource bundle if present so Bundle.module resolves inside the .app
BIN_DIR="$(dirname "${BIN_PATH}")"
RESOURCE_BUNDLE="${BIN_DIR}/BetterMacTrackpad_BetterMacTrackpad.bundle"
if [[ -d "${RESOURCE_BUNDLE}" ]]; then
    cp -R "${RESOURCE_BUNDLE}" "${RESOURCES_DIR}/"
fi

# Generate macOS AppIcon.icns from AppIcon.png
ICON_SRC="${ROOT_DIR}/Sources/BetterMacTrackpad/Resources/AppIcon.png"
if [[ -f "${ICON_SRC}" ]] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
    ICONSET_DIR="${DIST_DIR}/AppIcon.iconset"
    rm -rf "${ICONSET_DIR}"
    mkdir -p "${ICONSET_DIR}"
    for size in 16 32 128 256 512; do
        sips -z "${size}" "${size}" "${ICON_SRC}" --out "${ICONSET_DIR}/icon_${size}x${size}.png" >/dev/null
        double=$((size * 2))
        sips -z "${double}" "${double}" "${ICON_SRC}" --out "${ICONSET_DIR}/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"
    rm -rf "${ICONSET_DIR}"
fi

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>BetterMacTrackpad</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 mhlohh. MIT License.</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>BetterMacTrackpad uses Accessibility access to freeze the cursor while you slide along the left or right edge of your trackpad.</string>
</dict>
</plist>
EOF

echo "Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

if [[ "${CREATE_ZIP:-0}" == "1" ]]; then
    ZIP_PATH="${DIST_DIR}/${APP_NAME}-${ARCH}.zip"
    rm -f "${ZIP_PATH}"
    (cd "${DIST_DIR}" && ditto -c -k --sequesterRsrc --keepParent "${APP_NAME}.app" "${ZIP_PATH}")
    echo "Created release archive at ${ZIP_PATH}"
fi

if [[ "${CREATE_DMG:-0}" == "1" ]]; then
    DMG_PATH="${DIST_DIR}/${APP_NAME}-${ARCH}.dmg"
    DMG_STAGE="${DIST_DIR}/dmg-stage"
    rm -rf "${DMG_STAGE}" "${DMG_PATH}"
    mkdir -p "${DMG_STAGE}"
    cp -R "${APP_BUNDLE}" "${DMG_STAGE}/${APP_NAME}.app"
    ln -s /Applications "${DMG_STAGE}/Applications"
    hdiutil create -volname "${APP_NAME}" -srcfolder "${DMG_STAGE}" -ov -format UDZO "${DMG_PATH}"
    rm -rf "${DMG_STAGE}"
    echo "Created DMG installer at ${DMG_PATH}"
fi

echo "Done: ${APP_BUNDLE}"
