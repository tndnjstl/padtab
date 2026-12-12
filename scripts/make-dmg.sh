#!/bin/bash
# 설치용 DMG 만들기 (PadTab.app + Applications 바로가기) → build/PadTab-<버전>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build-app.sh
VERSION="$(cat VERSION)"
STAGE="build/dmg"
DMG="build/PadTab-${VERSION}.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R build/PadTab.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "PadTab ${VERSION}" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
echo "✓ $DMG"
