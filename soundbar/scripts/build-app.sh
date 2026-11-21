#!/bin/zsh
# Builds the double-clickable Soundbar.app from the SPM release binary.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> swift build -c release"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/Soundbar"
[[ -x "$BIN" ]] || { echo "error: binary not found at $BIN"; exit 1; }

# The virtual output is what gives the whole system a real "total volume"
# stage. It is optional: without it, total volume controls the selected
# device directly and per-app gain still works.
echo "==> building Proxy Audio Device"
./scripts/build-audio-driver.sh >/dev/null
DRIVER="$PWD/.build/audio-driver/ProxyAudioDevice.driver"
[[ -d "$DRIVER" ]] || { echo "error: driver not built at $DRIVER"; exit 1; }

echo "==> packaging Soundbar.app"
rm -rf Soundbar.app
mkdir -p Soundbar.app/Contents/MacOS Soundbar.app/Contents/Resources/Drivers
cp "$BIN" Soundbar.app/Contents/MacOS/Soundbar
chmod +x Soundbar.app/Contents/MacOS/Soundbar
ditto "$DRIVER" Soundbar.app/Contents/Resources/Drivers/ProxyAudioDevice.driver
cp scripts/install-audio-driver.sh Soundbar.app/Contents/Resources/install-audio-driver.sh
chmod +x Soundbar.app/Contents/Resources/install-audio-driver.sh
cp Resources/AppIcon.icns Soundbar.app/Contents/Resources/AppIcon.icns
printf 'APPL????' > Soundbar.app/Contents/PkgInfo

# Bundle metadata. This MUST live inside the .app: LSUIElement keeps it as a
# tray-only app, CFBundleIdentifier stabilises TCC permission grants, and
# NSAudioCaptureUsageDescription drives the System Audio prompt.
# (The old script wiped Soundbar.app without restoring this file, leaving an
# unlaunchable bundle after every rebuild.)
cat > Soundbar.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Soundbar</string>
    <key>CFBundleIdentifier</key>
    <string>com.soundbar.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Soundbar</string>
    <key>CFBundleDisplayName</key>
    <string>Soundbar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.2</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Soundbar needs System Audio access to adjust individual app volumes via CoreAudio process taps.</string>
</dict>
</plist>
PLIST

/usr/bin/codesign --force --deep --sign - --entitlements Resources/Soundbar.entitlements Soundbar.app
echo "==> done: ./Soundbar.app"
echo "    Copy to /Applications:  cp -R Soundbar.app /Applications/"
echo "    Launch at login: System Settings > General > Login Items > + > Soundbar"
