#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

CONFIG="${1:-release}"
echo "▶ Building GlassDeck ($CONFIG)..."
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
APP_DIR="$ROOT_DIR/GlassDeck.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"
mkdir -p "$APP_DIR/Contents/Helpers"

cp "$BIN_DIR/GlassDeckApp" "$APP_DIR/Contents/MacOS/GlassDeckApp"

if [[ -f "$ROOT_DIR/Assets/AppIconSource.png" ]]; then
    ICON_TMP="$(mktemp -d)"
    ICONSET_DIR="$ICON_TMP/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"
    sips -z 16 16     "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
    sips -z 32 32     "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
    sips -z 32 32     "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
    sips -z 64 64     "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
    sips -z 128 128   "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
    sips -z 256 256   "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
    sips -z 256 256   "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
    sips -z 512 512   "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
    sips -z 512 512   "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
    sips -z 1024 1024 "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
    rm -rf "$ICON_TMP"
fi

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>GlassDeckApp</string>
    <key>CFBundleIdentifier</key>
    <string>com.glassdeck.studio</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>GlassDeck</string>
    <key>CFBundleDisplayName</key>
    <string>GlassDeck</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>GlassDeck captures real-time audio from its Deck A and Deck B YouTube Music players so it can run 3-band Kill EQ, resonant filters, FX, crossfading, and headphone cueing.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>GlassDeck uses audio capture permissions solely to route internal Deck A and Deck B audio through the mixer.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>GlassDeck discovers Google Home and Chromecast devices on your local Wi-Fi to cast your live DJ mix over the air.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_googlecast._tcp</string>
    </array>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

# Auto-detect stable Apple Development / Developer ID signing identity (prevents TCC re-prompts on rebuild).
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk '/"Apple Development:|"Developer ID Application:/ { print $2; exit }' || true)"
fi
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="-"
    SIGN_LABEL="ad-hoc (-)"
else
    SIGN_LABEL="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -v sha="$SIGN_IDENTITY" '$2 == sha { sub(/^[^"]*"/, ""); sub(/"$/, ""); print; exit }' || true)"
    SIGN_LABEL="${SIGN_LABEL:-$SIGN_IDENTITY}"
fi

# Package two isolated Deck Helper apps with distinct bundle IDs so macOS WebKit GPU audio processes stay isolated.
for DECK in A B; do
    LOWER="$(echo "$DECK" | tr '[:upper:]' '[:lower:]')"
    HELPER_APP="$APP_DIR/Contents/Helpers/GlassDeckAgent${DECK}.app"
    mkdir -p "$HELPER_APP/Contents/MacOS"
    cp "$BIN_DIR/GlassDeckAgent" "$HELPER_APP/Contents/MacOS/GlassDeckAgent${DECK}"

    cat > "$HELPER_APP/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>GlassDeckAgent${DECK}</string>
    <key>CFBundleIdentifier</key>
    <string>com.glassdeck.agent.${LOWER}</string>
    <key>CFBundleName</key>
    <string>GlassDeckAgent${DECK}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
EOF
    codesign --force --sign "$SIGN_IDENTITY" "$HELPER_APP" >/dev/null
done

codesign --force --sign "$SIGN_IDENTITY" "$APP_DIR" >/dev/null
echo "🔐 Signed GlassDeck.app with: $SIGN_LABEL"
echo "✅ Bundled GlassDeck.app at $APP_DIR"
