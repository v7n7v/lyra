#!/usr/bin/env bash
# Runs the test suite with Xcode's toolchain. Extra arguments go to `swift test`,
# for example: ./Scripts/test.sh --filter LibraryBridgeTests
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
exec swift test "$@"
