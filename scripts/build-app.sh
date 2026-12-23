#!/bin/bash
# DevDeck.app을 dist/에 만든다. --install을 붙이면 /Applications에도 넣는다.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=dist/DevDeck.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/DevDeck "$APP/Contents/MacOS/"
if [ ! -f .build/AppIcon.icns ]; then
  swift scripts/icon.swift .build/AppIcon.iconset
  iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
fi
cp .build/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.devdeck</string>
<key>CFBundleName</key><string>DevDeck</string>
<key>CFBundleExecutable</key><string>DevDeck</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>ko</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSCameraUsageDescription</key><string>USB로 연결한 iPhone의 화면을 캡처하고 녹화할 때 사용합니다.</string>
<key>NSMicrophoneUsageDescription</key><string>iPhone 화면을 녹화할 때 기기의 소리를 함께 담습니다.</string>
</dict></plist>
P
# 같은 인증서로 서명해야 다시 빌드해도 카메라 권한이 유지된다. 없으면 임시 서명.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
echo "완성: $PWD/$APP"
if [ "${1:-}" = "--install" ]; then ditto "$APP" /Applications/DevDeck.app; echo "설치: /Applications/DevDeck.app"; fi
