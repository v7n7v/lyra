#!/usr/bin/env bash
# Runs every test of both packages and the release-warning check, with Xcode's toolchain:
#   1. Core (the shared package): swift test --package-path Core
#   2. the Mac app (the root package): swift test
#   3. swift build -c release for both packages must print no "warning:" lines.
# Exits non-zero when any step fails. Usage: ./Scripts/test_all.sh
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

failed=0

step() {
    echo
    echo "==> $*"
}

step "Core tests (swift test --package-path Core)"
if ! swift test --package-path Core; then
    echo "FAILED: Core tests"
    failed=1
fi

step "Mac tests (swift test)"
if ! swift test; then
    echo "FAILED: Mac tests"
    failed=1
fi

release_warnings() {
    local label="$1"; shift
    local log
    log="$(mktemp)"
    if ! swift build -c release "$@" >"$log" 2>&1; then
        cat "$log"
        echo "FAILED: release build ($label)"
        failed=1
        rm -f "$log"
        return
    fi
    local count
    count="$(grep -c "warning:" "$log" || true)"
    echo "release warnings ($label): $count"
    if [[ "$count" != "0" ]]; then
        grep "warning:" "$log"
        echo "FAILED: release build ($label) has warnings"
        failed=1
    fi
    rm -f "$log"
}

step "Release build warnings"
release_warnings "Core" --package-path Core
release_warnings "Mac"

echo
if [[ "$failed" != "0" ]]; then
    echo "test_all: FAILED"
    exit 1
fi
echo "test_all: all passed"
