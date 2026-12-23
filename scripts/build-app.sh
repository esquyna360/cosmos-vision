#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(plutil -extract version raw -o - package.json)"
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
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleIdentifier</key><string>local.deskagent</string>
  <key>CFBundleName</key><string>Cosmos Vision</string>
  <key>CFBundleDisplayName</key><string>Cosmos Vision</string>
  <key>CFBundleExecutable</key><string>CosmosVision</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Hear your voice commands to control the Mac.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Transcribe your voice commands.</string>
  <key>NSScreenCaptureUsageDescription</key><string>See the window you ask about.</string>
</dict>
</plist>
PLIST
permission_texts() {
  mkdir -p "$APP/Contents/Resources/$1.lproj"
  printf '"NSMicrophoneUsageDescription" = "%s";\n"NSSpeechRecognitionUsageDescription" = "%s";\n"NSScreenCaptureUsageDescription" = "%s";\n' "$2" "$3" "$4" > "$APP/Contents/Resources/$1.lproj/InfoPlist.strings"
}
permission_texts en "Hear your voice commands to control the Mac." "Transcribe your voice commands." "See the window you ask about."
permission_texts pt "Ouvir seus comandos de voz para controlar o Mac." "Transcrever seus comandos de voz." "Ver a janela sobre a qual você pede algo."
permission_texts es "Escuchar tus comandos de voz para controlar la Mac." "Transcribir tus comandos de voz." "Ver la ventana sobre la que pides algo."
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
