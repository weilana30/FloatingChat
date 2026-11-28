#!/bin/bash
# Build FloatingChat and wrap it into build/FloatingChat.app.
# Signs with the stable local identity "FloatingChat Local Signing" when present
# (keeps the Screen Recording grant across rebuilds); otherwise ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/FloatingChat"

APP="build/FloatingChat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FloatingChat"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.floatingchat.app</string>
    <key>CFBundleName</key><string>FloatingChat</string>
    <key>CFBundleExecutable</key><string>FloatingChat</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSScreenCaptureUsageDescription</key><string>FloatingChat captures one screenshot of your screen or a chosen window each time you send a question.</string>
    <key>NSMicrophoneUsageDescription</key><string>FloatingChat listens through your microphone only while you dictate a question with the mic button.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>FloatingChat turns your speech into text when you dictate a question. Recognition runs on your Mac when possible.</string>
</dict>
</plist>
PLIST

IDENTITY="FloatingChat Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign -s "$IDENTITY" --force --deep "$APP"
else
    codesign -s - --force --deep "$APP"
fi
echo "Built $APP"
