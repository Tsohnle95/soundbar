#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-audio-driver.sh
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="SoundScroller.app"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources/Drivers"
cp "$BIN_DIR/SoundScroller" "$APP/Contents/MacOS/SoundScroller"
chmod +x "$APP/Contents/MacOS/SoundScroller"
ditto ".build/audio-driver/ProxyAudioDevice.driver" "$APP/Contents/Resources/Drivers/ProxyAudioDevice.driver"
cp "scripts/install-audio-driver.sh" "$APP/Contents/Resources/install-audio-driver.sh"
chmod +x "$APP/Contents/Resources/install-audio-driver.sh"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>SoundScroller</string>
    <key>CFBundleIdentifier</key><string>com.soundbar.soundscroller</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Sound Scroller</string>
    <key>CFBundleDisplayName</key><string>Sound Scroller</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.2</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAudioCaptureUsageDescription</key><string>Sound Scroller captures system audio to apply software master volume to USB outputs.</string>
</dict>
</plist>
PLIST
SIGN_IDENTITY="${SOUND_SCROLLER_SIGN_IDENTITY:--}"
/usr/bin/codesign --force --sign "$SIGN_IDENTITY" "$APP"
echo "Built $PWD/$APP"
