#!/bin/bash
# Builds "Loka Media.app" into ./build using only the Command Line Tools.
#   ./build.sh          build the app
#   ./build.sh run      build and launch it
#   ./build.sh dist     build and package a DMG for distribution
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Loka Media.app"

swift build -c release --product MediaProcessor
BIN="$(swift build -c release --show-bin-path)/MediaProcessor"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MediaProcessor"

# SwiftPM stamps the binary as built with the SDK of its *deployment target* (macOS 14),
# which makes macOS run the app in its legacy appearance. Record the SDK it was really
# built with, so it gets the current system design (Liquid Glass on macOS 26 and later).
SDK_VERSION="$(xcrun --show-sdk-version)"
vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace \
    -output "$APP/Contents/MacOS/MediaProcessor" "$APP/Contents/MacOS/MediaProcessor" 2>/dev/null

# App icon (regenerated only when missing).
if [ ! -f build/AppIcon.icns ]; then
    swift scripts/make-icon.swift build/icon-1024.png
    ICONSET=build/AppIcon.iconset
    rm -rf "$ICONSET" && mkdir -p "$ICONSET"
    for size in 16 32 128 256 512; do
        sips -z $size $size build/icon-1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        sips -z $((size * 2)) $((size * 2)) build/icon-1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o build/AppIcon.icns
    rm -rf "$ICONSET"
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Loka Media</string>
    <key>CFBundleDisplayName</key><string>Loka Media</string>
    <key>CFBundleIdentifier</key><string>local.lokamedia.app</string>
    <key>CFBundleExecutable</key><string>MediaProcessor</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.1</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF

# libwebp is linked into the app, so its licence travels with it.
cp /opt/homebrew/opt/webp/COPYING "$APP/Contents/Resources/libwebp-LICENSE.txt"

codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Built $APP"

if [ "${1:-}" = "dist" ]; then
    # Disk image with the app and a shortcut to /Applications, for drag-to-install.
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
    DMG="build/Loka-Media-$VERSION.dmg"
    STAGE="$(mktemp -d)"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "Loka Media" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null 2>&1
    rm -rf "$STAGE"
    echo "Packaged $DMG"
fi

if [ "${1:-}" = "run" ]; then
    open "$APP"
fi
