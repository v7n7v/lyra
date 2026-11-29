#!/usr/bin/env bash
# Runs the Mac package's tests with Xcode's toolchain (Core's tests: Scripts/test_all.sh). Extra arguments go to `swift test`,
# for example: ./Scripts/test.sh --filter StreamAdaptersTests
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
exec swift test "$@"
