#!/usr/bin/env bash
# Regenerates the bundled sound-pad sounds in Assets/Sounds (WAVs, catalog.json, CREDITS.md).
#
#   ./Scripts/generate_sounds.sh            render everything, then run the analysis pass
#   ./Scripts/generate_sounds.sh --check    analyse the committed files only
#
# Every sound is synthesized by Scripts/SoundForge/main.swift (no downloads, seeded and deterministic,
# so running it twice writes identical bytes). Part of Lyra, GPL-3.0.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/soundforge.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -O -swift-version 5 -o "$BUILD_DIR/SoundForge" "$ROOT_DIR/Scripts/SoundForge/main.swift"
"$BUILD_DIR/SoundForge" --out "$ROOT_DIR/Assets/Sounds" "$@"
