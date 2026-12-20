#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CONFIGURATION="${1:-debug}"

case "${CONFIGURATION}" in
    debug|release)
        ;;
    -h|--help)
        echo "usage: ./scripts/package-app.sh [debug|release]"
        exit 0
        ;;
    *)
        echo "usage: ./scripts/package-app.sh [debug|release]" >&2
        exit 1
        ;;
esac

APP_NAME="Wisp"
BUNDLE_ID="com.relevatist.wisp"
APP_VERSION="0.1.0"
BUILD_NUMBER="1"
ENTITLEMENTS_PLIST="${SCRIPT_DIR}/Wisp.entitlements"
SIGN_IDENTITY="${WISP_SIGN_IDENTITY:-"-"}"

if [[ ! -f "${ENTITLEMENTS_PLIST}" ]]; then
    echo "error: entitlements plist not found at ${ENTITLEMENTS_PLIST}" >&2
    exit 1
fi

cd "${ROOT_DIR}"

swift build --only-use-versions-from-resolved-file -c "${CONFIGURATION}" --product "${APP_NAME}"
BIN_DIR="$(swift build --only-use-versions-from-resolved-file -c "${CONFIGURATION}" --show-bin-path)"
BIN_PATH="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${BIN_PATH}" ]]; then
    echo "error: built executable not found at ${BIN_PATH}" >&2
    exit 1
fi

APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

codesign --force --deep \
    --entitlements "${ENTITLEMENTS_PLIST}" \
    --sign "${SIGN_IDENTITY}" \
    "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "Packaged and signed ${APP_BUNDLE} (${CONFIGURATION})"
