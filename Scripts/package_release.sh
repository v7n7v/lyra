#!/usr/bin/env bash
# Builds the public download: a universal (Apple Silicon + Intel), hardened-runtime,
# ad-hoc signed Lyra.app (no personal signing identity embedded; includes the CC0 Learn Lyra sample
# songs in Contents/Resources/Samples), zipped with a
# SHA-256 checksum, ready to attach to a GitHub Release.
#
#   ./Scripts/package_release.sh 1.0.0
set -euo pipefail

VERSION="${1:?usage: Scripts/package_release.sh <version>}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

LYRA_UNIVERSAL=1 SIGN_IDENTITY=- LYRA_VERSION="$VERSION" ./Scripts/bundle_app.sh release

# The Learn Lyra sample songs must be inside the app (bundle_app.sh copies them): refuse to ship without them.
SAMPLE_COUNT="$( (find Lyra.app/Contents/Resources/Samples -name '*.m4a' 2>/dev/null || true) | wc -l | tr -d ' ')"
if [[ "$SAMPLE_COUNT" -lt 1 ]]; then
    echo "error: Lyra.app has no sample songs in Contents/Resources/Samples (run Scripts/fetch_samples.sh)" >&2
    exit 1
fi
echo "🎵 $SAMPLE_COUNT sample songs bundled"

mkdir -p dist
ZIP_NAME="Lyra-${VERSION}-macOS.zip"
rm -f "dist/$ZIP_NAME" "dist/$ZIP_NAME.sha256"
ditto -c -k --sequesterRsrc --keepParent Lyra.app "dist/$ZIP_NAME"
(cd dist && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")

echo "📦 dist/$ZIP_NAME"
cat "dist/$ZIP_NAME.sha256"
