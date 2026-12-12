#!/bin/bash
# PadTab.app 만들기
#   scripts/build-app.sh            → build/PadTab.app
#   scripts/build-app.sh --install  → /Applications/PadTab.app 에 설치하고 다시 실행
set -euo pipefail
cd "$(dirname "$0")/.."

# Xcode 라이선스 동의 없이도 빌드되도록 Command Line Tools 를 쓴다
if [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

VERSION="$(cat VERSION 2>/dev/null || echo 0.1.0)"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

echo "▶ 빌드 (release)"
swift build -c release --arch arm64 2>&1 | grep -Ev '^\[[0-9]+/[0-9]+\]' || true
BIN=".build/arm64-apple-macosx/release/PadTab"
[ -x "$BIN" ] || BIN=".build/release/PadTab"
[ -x "$BIN" ] || { echo "빌드 결과가 없습니다"; exit 1; }

APP="build/PadTab.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PadTab"

echo "▶ 아이콘"
ICONSET="build/AppIcon.iconset"
if [ ! -f build/AppIcon.icns ] || [ scripts/make-icon.swift -nt build/AppIcon.icns ]; then
  rm -rf "$ICONSET"
  swift scripts/make-icon.swift "$ICONSET" >/dev/null
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.tndnjstl.padtab</string>
  <key>CFBundleName</key><string>PadTab</string>
  <key>CFBundleDisplayName</key><string>PadTab</string>
  <key>CFBundleExecutable</key><string>PadTab</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>CFBundleDevelopmentRegion</key><string>ko</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>com.tndnjstl.padtab</string>
      <key>CFBundleURLSchemes</key><array><string>padtab</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# 서명: 개발자 인증서가 있으면 그걸로 (다시 빌드해도 서명이 같아 권한이 유지된다), 없으면 ad-hoc
IDENTITY="${PADTAB_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  echo "▶ 서명: $IDENTITY"
  codesign --force --timestamp=none --sign "$IDENTITY" --identifier com.tndnjstl.padtab "$APP"
else
  echo "▶ 서명: ad-hoc (개발자 인증서 없음 — 다시 빌드하면 권한을 다시 켜야 할 수 있음)"
  codesign --force --sign - --identifier com.tndnjstl.padtab "$APP"
fi
codesign --verify --strict "$APP"

echo "✓ $APP"

if [ "${1:-}" = "--install" ]; then
  echo "▶ /Applications 에 설치"
  pkill -x PadTab 2>/dev/null || true
  sleep 0.5
  rm -rf /Applications/PadTab.app
  cp -R "$APP" /Applications/PadTab.app
  open /Applications/PadTab.app
  echo "✓ /Applications/PadTab.app 실행"
fi
