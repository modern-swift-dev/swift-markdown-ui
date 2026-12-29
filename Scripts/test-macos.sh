#!/bin/bash
# Runs the macOS tests without putting the login session at risk: one run at a time on this Mac, across all
# checkouts, and none that holds too many windows, takes too long or outlives this script.
#
# Usage: Scripts/test-macos.sh [swift test options, such as --filter or --skip]
set -euo pipefail

lock="$HOME/Library/Caches/swift-markdown-ui-tests.lock"
if [[ "${1:-}" != --locked ]]; then
    exec /usr/bin/lockf -k "$lock" "$0" --locked "$@"
fi
shift

cd "$(dirname "$0")/.."
checkout="$(pwd -P)"
swift build --build-tests
swiftc Scripts/WindowGuard.swift -o .build/WindowGuard

.build/WindowGuard "$checkout" &
guard=$!
end_run() {
    kill "$guard" 2>/dev/null || true
    pkill -KILL -f "/(xctest|swiftpm-testing-helper) .*$checkout/\.build/" || true
}
trap end_run EXIT
trap 'exit 130' INT TERM HUP

swift test --skip-build "$@" &
wait $!
