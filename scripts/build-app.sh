#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP="build/Cosmos Vision.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/CosmosVision "$APP/Contents/MacOS/CosmosVision"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.deskagent</string>
  <key>CFBundleName</key><string>Cosmos Vision</string>
  <key>CFBundleDisplayName</key><string>Cosmos Vision</string>
  <key>CFBundleExecutable</key><string>CosmosVision</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Ouvir seus comandos de voz para controlar o Mac.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Transcrever seus comandos de voz no próprio Mac.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Ler o texto da tela por OCR quando o app não expõe acessibilidade.</string>
</dict>
</plist>
PLIST
IDENTITY="${COSMOS_VISION_SIGN_IDENTITY:-$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/{print $2; exit}')}"
cat > build/entitlements.plist <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
ENT
codesign --force --options runtime --entitlements build/entitlements.plist --sign "${IDENTITY:--}" "$APP"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|TeamIdentifier|Authority" | head -3
