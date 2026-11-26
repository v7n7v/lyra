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
    codesign --force --sign - "$HELPER_APP" >/dev/null 2>&1 || true
done

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
echo "✅ Bundled GlassDeck.app at $APP_DIR"
