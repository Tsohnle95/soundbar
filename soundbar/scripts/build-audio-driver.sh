#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VENDOR_DIR="$PROJECT_DIR/Vendor/ProxyAudioDevice"
BUILD_DIR="$PROJECT_DIR/.build/audio-driver"
BUNDLE="$BUILD_DIR/ProxyAudioDevice.driver"
CONTENTS="$BUNDLE/Contents"

mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/English.lproj"

clang++ \
    -std=gnu++14 \
    -stdlib=libc++ \
    -fblocks \
    -bundle \
    -arch arm64 \
    -arch x86_64 \
    -mmacosx-version-min=14.0 \
    -O2 \
    -I"$VENDOR_DIR" \
    -I"$VENDOR_DIR/proxyAudioDevice/PublicUtility" \
    -I"$VENDOR_DIR/shared" \
    "$VENDOR_DIR/AudioRingBuffer.cpp" \
    "$VENDOR_DIR/proxyAudioDevice/PublicUtility/CAHostTimeBase.cpp" \
    "$VENDOR_DIR/proxyAudioDevice/PublicUtility/CADebugMacros.cpp" \
    "$VENDOR_DIR/proxyAudioDevice/PublicUtility/CADebugPrintf.cpp" \
    "$VENDOR_DIR/proxyAudioDevice/PublicUtility/CAMutex.cpp" \
    "$VENDOR_DIR/utilities.cpp" \
    "$VENDOR_DIR/shared/AudioDevice.cpp" \
    "$VENDOR_DIR/ProxyAudioDevice.cpp" \
    -framework CoreAudio \
    -framework CoreFoundation \
    -framework Carbon \
    -framework IOKit \
    -o "$CONTENTS/MacOS/ProxyAudioDevice"

cp "$VENDOR_DIR/Info.plist" "$CONTENTS/Info.plist"
plutil -replace CFBundleExecutable -string ProxyAudioDevice "$CONTENTS/Info.plist"
plutil -replace CFBundleIdentifier -string net.briankendall.ProxyAudioDevice "$CONTENTS/Info.plist"
plutil -replace CFBundleName -string ProxyAudioDevice "$CONTENTS/Info.plist"
plutil -replace CFBundleShortVersionString -string 1.1.0b1 "$CONTENTS/Info.plist"
plutil -replace CFBundleVersion -string 1.1.0b1 "$CONTENTS/Info.plist"
cp "$VENDOR_DIR/DeviceIcon.icns" "$CONTENTS/Resources/DeviceIcon.icns"
cp "$VENDOR_DIR/proxyAudioDevice/English.lproj/Localizable.strings" "$CONTENTS/Resources/English.lproj/Localizable.strings"

# A local ad hoc signature preserves bundle integrity but is not a Developer ID signature.
/usr/bin/codesign --force --sign - --timestamp=none "$BUNDLE"
/usr/bin/codesign --verify --strict --deep "$BUNDLE"

echo "$BUNDLE"
