#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

LAUNCH=true
for arg in "$@"; do
    case "${arg}" in
        --no-launch) LAUNCH=false ;;
    esac
done

APP="Melograph.app"
BUNDLE_ID="com.melograph.app"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' AppInfo.plist 2>/dev/null || true)"
VERSION="${VERSION:-1.1.0}"

if [[ ! -f Assets/AppIcon.icns ]]; then
    echo "Generating app icon..."
    swift Scripts/GenerateAppIcon.swift
fi

echo "Building Melograph ${VERSION} (release)..."
swift build -c release

# Ask SwiftPM for the actual architecture-specific output directory instead of
# assuming .build/release. This keeps resource-bundle packaging reliable across
# Xcode/SwiftPM versions and Apple Silicon build layouts.
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="${BIN_DIR}/Melograph"
if [[ ! -x "${BIN}" ]]; then
    echo "error: expected binary not found at ${BIN}" >&2
    exit 1
fi

echo "Self-test..."
"${BIN}" --xor-self-test
echo "Transcription self-test..."
"${BIN}" --transcribe-self-test

echo "Assembling ${APP}..."
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS"
mkdir -p "${APP}/Contents/Resources/Web"
cp "${BIN}" "${APP}/Contents/MacOS/Melograph"
chmod +x "${APP}/Contents/MacOS/Melograph"
cp AppInfo.plist "${APP}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleGetInfoString Melograph ${VERSION}" \
    "${APP}/Contents/Info.plist" 2>/dev/null || true

RESOURCE_BUNDLE="${BIN_DIR}/Melograph_Melograph.bundle"
if [[ -d "${RESOURCE_BUNDLE}" ]]; then
    cp -R "${RESOURCE_BUNDLE}" "${APP}/Contents/Resources/"
else
    echo "warning: SwiftPM resource bundle was not found at ${RESOURCE_BUNDLE}." >&2
    echo "         Direct Web/Sample resources will still be packaged." >&2
fi

if [[ -d Sources/Melograph/Web ]]; then
    cp -R Sources/Melograph/Web/. "${APP}/Contents/Resources/Web/"
fi
if [[ -d Sources/Melograph/Sample ]]; then
    mkdir -p "${APP}/Contents/Resources/Sample"
    cp -R Sources/Melograph/Sample/. "${APP}/Contents/Resources/Sample/"
fi

if [[ -f Assets/AppIcon.icns ]]; then
    cp Assets/AppIcon.icns "${APP}/Contents/Resources/"
fi

echo "Signing ${APP}..."
xattr -cr "${APP}" 2>/dev/null || true
codesign --force --sign - --identifier "${BUNDLE_ID}" --timestamp=none "${APP}/Contents/MacOS/Melograph"
codesign --force --sign - --identifier "${BUNDLE_ID}" --timestamp=none "${APP}"

plutil -lint "${APP}/Contents/Info.plist" >/dev/null
codesign --verify --verbose=2 "${APP}" 2>/dev/null || codesign --verify "${APP}"

if [[ -x /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister ]]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$(pwd)/${APP}" 2>/dev/null || true
fi

echo "Done: ${APP} (v${VERSION})"
if [[ "${LAUNCH}" == "true" ]]; then
    pkill -x Melograph 2>/dev/null || true
    sleep 0.2
    echo "Launching..."
    open "${APP}"
fi
