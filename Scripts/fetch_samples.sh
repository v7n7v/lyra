#!/usr/bin/env bash
# Re-creates Assets/Samples/*.m4a from scratch: the five CC0 sample songs Lyra's "Learn Lyra" tutorial uses.
#
#   ./Scripts/fetch_samples.sh
#
# "Free Rhythm Game Music Pack 1" by Tricks & Traps, CC0 1.0 (public domain):
#   https://opengameart.org/content/free-rhythm-game-music-pack-1
#
# Steps (in a fresh temp directory, so a failed run never leaves half-written files in Assets/Samples):
#   1. download each WAV with curl -fL,
#   2. verify its pinned SHA-256 (a mismatch aborts the run; nothing in Assets/Samples is touched),
#   3. convert to AAC 192 kbps m4a with afconvert,
#   4. tag title / artist / album / comment with Scripts/tag_samples.swift (audio stream untouched),
#   5. replace Assets/Samples/*.m4a with the results and delete the temp WAVs.
# Idempotent: running it again produces the same set of files. Needs network access, afconvert (macOS)
# and the Xcode toolchain (for the tagging step).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

BASE_URL="https://opengameart.org/sites/default/files"
DEST_DIR="$ROOT_DIR/Assets/Samples"

# source WAV | SHA-256 | output m4a
SAMPLES=(
    "2_starting_over.wav|07f5b8350ae0deb9e1e03c0360cc3643cbd224eefd09b80193e8dbc27429b4a0|starting-over.m4a"
    "7_lost_utopia.wav|013c84557e8ed146a9dc7b2f7b06a9f333a377e99831194bce3f2c643f697ece|lost-utopia.m4a"
    "5_flying_temple.wav|186937fc33649f4406e49ddb633d6cda5f253de9ef5996ffb8dbb6850d8506c6|flying-temple.m4a"
    "1_ascend.wav|99b7a35e32d760cb3b7d5b1b66801be25a0650b35ad5ff43654b73d086b8a012|ascend.m4a"
    "6_glory_days.wav|665f2266a5bef60cb07f9df1272231997b88d224e835828b1dd53b7d6039cea0|glory-days.m4a"
)

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lyra-samples.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
mkdir -p "$WORK_DIR/wav" "$WORK_DIR/out" "$WORK_DIR/tool"

echo "▶ Downloading and verifying ${#SAMPLES[@]} songs..."
for ENTRY in "${SAMPLES[@]}"; do
    IFS='|' read -r WAV SUM OUT <<< "$ENTRY"
    curl -fL --retry 3 --silent --show-error -o "$WORK_DIR/wav/$WAV" "$BASE_URL/$WAV"
    ACTUAL="$(shasum -a 256 "$WORK_DIR/wav/$WAV" | awk '{ print $1 }')"
    if [[ "$ACTUAL" != "$SUM" ]]; then
        echo "✗ $WAV: SHA-256 mismatch" >&2
        echo "    expected $SUM" >&2
        echo "    got      $ACTUAL" >&2
        exit 1
    fi
    echo "  ✓ $WAV"
done

echo "▶ Converting to AAC 192 kbps..."
for ENTRY in "${SAMPLES[@]}"; do
    IFS='|' read -r WAV SUM OUT <<< "$ENTRY"
    afconvert -f m4af -d aac -b 192000 "$WORK_DIR/wav/$WAV" "$WORK_DIR/out/$OUT"
done
rm -rf "$WORK_DIR/wav"

echo "▶ Tagging (title, artist, album, comment)..."
swiftc -O "$ROOT_DIR/Scripts/tag_samples.swift" -o "$WORK_DIR/tool/tag_samples"
"$WORK_DIR/tool/tag_samples" "$WORK_DIR"/out/*.m4a

echo "▶ Installing into Assets/Samples..."
mkdir -p "$DEST_DIR"
rm -f "$DEST_DIR"/*.m4a
mv "$WORK_DIR"/out/*.m4a "$DEST_DIR/"

echo "✅ Wrote $(find "$DEST_DIR" -name '*.m4a' | wc -l | tr -d ' ') songs to Assets/Samples:"
(cd "$DEST_DIR" && shasum -a 256 -- *.m4a)
