#!/usr/bin/env bash
# Builds Lyra.app (main app + two isolated YouTube deck helper apps).
#
#   ./Scripts/bundle_app.sh [release|debug]
#
# Environment:
#   SIGN_IDENTITY   codesign identity. Unset: use the first local
#                   "Apple Development"/"Developer ID" identity (keeps macOS
#                   permissions stable across rebuilds), else ad-hoc.
#                   "-" forces ad-hoc signing (used for public releases).
#   LYRA_VERSION    CFBundleShortVersionString (default 1.2.0)
#   LYRA_UNIVERSAL  1 = build a universal (arm64 + x86_64) binary
#   LYRA_DEV_HOOKS  1 = compile the test hooks (LYRA_AUTOLOAD_A/B, LYRA_DEMO, …) into
#                   an optimized build for local performance testing. Never set for releases.
#                   (Scripts/tutorial_showcase.sh uses it for the LYRA_TUTORIAL_* hooks.)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

CONFIG="${1:-release}"
VERSION="${LYRA_VERSION:-1.2.0}"
BUILD_NUMBER="$(git -C "$ROOT_DIR" rev-list --count HEAD 2>/dev/null || echo 1)"
ARCH_FLAGS=()
if [[ "${LYRA_UNIVERSAL:-0}" == "1" ]]; then
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi
if [[ "${LYRA_DEV_HOOKS:-0}" == "1" ]]; then
    ARCH_FLAGS+=(-Xswiftc -DLYRA_DEV_HOOKS)
fi

echo "▶ Building Lyra $VERSION ($CONFIG)..."
swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"
APP_DIR="$ROOT_DIR/Lyra.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Helpers"
cp "$BIN_DIR/Lyra" "$APP_DIR/Contents/MacOS/Lyra"

# App icon from the 1024px master (regenerate with Scripts/render_icon.swift).
if [[ -f "$ROOT_DIR/Assets/AppIconSource.png" ]]; then
    ICON_TMP="$(mktemp -d)"
    ICONSET_DIR="$ICON_TMP/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"
    for SIZE in 16 32 128 256 512; do
        sips -z "$SIZE" "$SIZE" "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_${SIZE}x${SIZE}.png" >/dev/null
        DOUBLE=$((SIZE * 2))
        sips -z "$DOUBLE" "$DOUBLE" "$ROOT_DIR/Assets/AppIconSource.png" --out "$ICONSET_DIR/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
    rm -rf "$ICON_TMP"
fi

# Learn Lyra sample songs (CC0, see Assets/Samples/CREDITS.md): Contents/Resources/Samples/<name>.m4a.
# The tutorial reads them from there (Bundle.main.resourceURL/Samples). Copied before signing, so the
# signature seals them. Re-create the files with Scripts/fetch_samples.sh.
SAMPLES_SRC="$ROOT_DIR/Assets/Samples"
if compgen -G "$SAMPLES_SRC/*.m4a" > /dev/null; then
    mkdir -p "$APP_DIR/Contents/Resources/Samples"
    cp "$SAMPLES_SRC"/*.m4a "$APP_DIR/Contents/Resources/Samples/"
    cp "$SAMPLES_SRC/CREDITS.md" "$APP_DIR/Contents/Resources/Samples/"
else
    echo "⚠️  No sample songs in Assets/Samples: Learn Lyra will have nothing to play (run Scripts/fetch_samples.sh)."
fi

# Sound pad sounds (synthesized by Scripts/SoundForge, GPL-3.0, see Assets/Sounds/CREDITS.md):
# Contents/Resources/Sounds/<id>.wav plus catalog.json. Copied before signing, so the signature seals them.
# Re-create the files with Scripts/generate_sounds.sh.
SOUNDS_SRC="$ROOT_DIR/Assets/Sounds"
if compgen -G "$SOUNDS_SRC/*.wav" > /dev/null && [[ -f "$SOUNDS_SRC/catalog.json" ]]; then
    rm -rf "$APP_DIR/Contents/Resources/Sounds"
    mkdir -p "$APP_DIR/Contents/Resources/Sounds"
    cp "$SOUNDS_SRC"/*.wav "$APP_DIR/Contents/Resources/Sounds/"
    cp "$SOUNDS_SRC/catalog.json" "$APP_DIR/Contents/Resources/Sounds/"
    cp "$SOUNDS_SRC/CREDITS.md" "$APP_DIR/Contents/Resources/Sounds/"
else
    echo "⚠️  No sounds in Assets/Sounds: the sound pads will be empty (run Scripts/generate_sounds.sh)."
fi

# Learn Lyra narration (recorded voices, see Scripts/generate_narration.sh): Contents/Resources/Narration/<voice>/.
NARRATION_SRC="$ROOT_DIR/Assets/Narration"
if [[ -d "$NARRATION_SRC/female" || -d "$NARRATION_SRC/male" ]]; then
    rm -rf "$APP_DIR/Contents/Resources/Narration"
    mkdir -p "$APP_DIR/Contents/Resources/Narration"
    for voice in female male; do
        [[ -d "$NARRATION_SRC/$voice" ]] && cp -R "$NARRATION_SRC/$voice" "$APP_DIR/Contents/Resources/Narration/"
    done
else
    echo "⚠️  No narration in Assets/Narration: the tutorial will be silent (run Scripts/generate_narration.sh)."
fi

# Bundle identifiers keep the app's original "com.glassdeck" prefix so existing
# installs keep their macOS permissions and YouTube sign-in.
cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Lyra</string>
    <key>CFBundleIdentifier</key>
    <string>com.glassdeck.studio</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Lyra</string>
    <key>CFBundleDisplayName</key>
    <string>Lyra</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.music</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Lyra captures the audio of its own Deck A and Deck B streaming players so it can run them through the mixer: EQ, filters, FX, crossfading and headphone cueing.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Lyra only uses audio capture to route its own Deck A and Deck B audio through the mixer. It never records your microphone.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Lyra discovers Google Home and Chromecast devices on your local network so you can cast your live mix.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_googlecast._tcp</string>
    </array>
    <key>NSAppTransportSecurity</key>
    <dict>
        <!-- Plain HTTP only for the local-network Cast stream; everything else must be HTTPS. -->
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

# Signing identity (see header). The identity's name is never printed.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk '/"Apple Development:|"Developer ID Application:/ { print $2; exit }' || true)"
fi
if [[ -z "${SIGN_IDENTITY:-}" || "$SIGN_IDENTITY" == "-" ]]; then
    SIGN_IDENTITY="-"
    SIGN_LABEL="ad-hoc"
else
    SIGN_LABEL="local developer identity"
fi

# Two isolated deck helper apps with distinct bundle IDs so each deck's WebKit
# audio process can be tapped separately.
for DECK in A B; do
    LOWER="$(echo "$DECK" | tr '[:upper:]' '[:lower:]')"
    HELPER_APP="$APP_DIR/Contents/Helpers/LyraAgent${DECK}.app"
    mkdir -p "$HELPER_APP/Contents/MacOS"
    cp "$BIN_DIR/LyraAgent" "$HELPER_APP/Contents/MacOS/LyraAgent${DECK}"

    cat > "$HELPER_APP/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>LyraAgent${DECK}</string>
    <key>CFBundleIdentifier</key>
    <string>com.glassdeck.agent.${LOWER}</string>
    <key>CFBundleName</key>
    <string>Lyra Deck ${DECK}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
</dict>
</plist>
EOF
    codesign --force --options runtime --sign "$SIGN_IDENTITY" "$HELPER_APP" >/dev/null
done

codesign --force --options runtime \
    --entitlements "$ROOT_DIR/Scripts/Lyra.entitlements" \
    --sign "$SIGN_IDENTITY" "$APP_DIR" >/dev/null
codesign --verify --deep --strict "$APP_DIR"
echo "🔐 Signed Lyra.app (hardened runtime, $SIGN_LABEL)"
echo "✅ Bundled Lyra.app at $APP_DIR"
