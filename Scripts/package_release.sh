#!/usr/bin/env bash
# Builds the public download: a universal (Apple Silicon + Intel), hardened-runtime,
# ad-hoc signed Lyra.app (no personal signing identity embedded), zipped with a
# SHA-256 checksum, ready to attach to a GitHub Release.
#
#   ./Scripts/package_release.sh 1.0.0
set -euo pipefail

VERSION="${1:?usage: Scripts/package_release.sh <version>}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

LYRA_UNIVERSAL=1 SIGN_IDENTITY=- LYRA_VERSION="$VERSION" ./Scripts/bundle_app.sh release

mkdir -p dist
ZIP_NAME="Lyra-${VERSION}-macOS.zip"
rm -f "dist/$ZIP_NAME" "dist/$ZIP_NAME.sha256"
ditto -c -k --sequesterRsrc --keepParent Lyra.app "dist/$ZIP_NAME"
(cd dist && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")

echo "📦 dist/$ZIP_NAME"
cat "dist/$ZIP_NAME.sha256"
