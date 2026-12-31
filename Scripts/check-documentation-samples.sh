#!/bin/bash
# Compiles the Swift samples of the README, the site's guides and the DocC articles, so they can't fall behind the API.
#
# The samples of a page form one program in Swift 6 mode, as if a reader pasted them into a main.swift in order.
# A sample can therefore use what the page showed before it. Two comments, on a line above a sample, change that:
#
#   <!-- separate example -->        The next sample starts a new program.
#   <!-- not compiled: <reason> -->  The next sample is skipped, because it is not code to run.
#
# Samples with the title "Package.swift" are parts of a manifest and are skipped too.
# A program that imports UIKit is compiled for iOS, and the others for macOS.
set -euo pipefail

cd "$(dirname "$0")/.."
programs="$(mktemp -d)"
trap 'rm -rf "$programs"' EXIT

for page in README.md $(find Documentation/Site Sources -name '*.md'); do
    awk -v page="$page" -v prefix="$programs/$(tr '/' '-' <<< "${page%.md}")" '
        function start() { program = sprintf("%s-%d.swift", prefix, ++count) }
        BEGIN { start() }
        # A sample the rules below would miss must not pass unnoticed.
        function fail(message) { printf "%s:%d: error: %s\n", page, NR, message > "/dev/stderr"; exit 1 }
        !inside && tolower($0) ~ /^[ \t>*+-]*(```+|~~~+)[ \t]*swift/ && !/^```swift( title="[^"]+")?$/ {
            fail("write this fence as ```swift or ```swift title=\"…\", without indentation")
        }
        !inside && skip && NF && !/^```swift/ { fail("expected the sample that is not compiled") }
        /^<!-- separate example -->$/ { start(); next }
        /^<!-- not compiled: .* -->$/ { skip = 1; next }
        /^```swift/ && !inside {
            inside = 1
            if (/title="Package.swift"$/) skip = 1
            if (!skip) printf "#sourceLocation(file: \"%s\", line: %d)\n", page, NR + 1 > program
            next
        }
        /^```$/ && inside { inside = 0; skip = 0; next }
        inside && !skip { print > program }
    ' "$page"
done

arch="$(uname -m)"
macos=("$(xcrun --sdk macosx --show-sdk-path)" "$arch-apple-macosx15.0")
ios=("$(xcrun --sdk iphonesimulator --show-sdk-path)" "$arch-apple-ios17.0-simulator")
ios_build=(-j 6 --triple "${ios[1]}" --sdk "${ios[0]}" --scratch-path .build/documentation-ios)

swift build -j 6 --quiet
swift build "${ios_build[@]}" --quiet
macos+=("$(swift build --show-bin-path)")
ios+=("$(swift build "${ios_build[@]}" --show-bin-path)")

compile() {
    cmark=.build/checkouts/swift-cmark # A debug build of the libraries needs its C modules.
    # Emitting SIL, unlike type checking, also diagnoses data races. A view that a sample only shows is unused.
    swiftc -swift-version 6 -module-name Example -warnings-as-errors -Wwarning NoUsage -suppress-notes \
        -sdk "$1" -target "$2" -I "$3" \
        -I "$cmark/src/include" -I "$cmark/extensions/include" -emit-sil -o /dev/null "$4" 2>&1 | sed '/\[#NoUsage\]/,/^$/d'
    return "${PIPESTATUS[0]}"
}
export -f compile

check() {
    xargs -0 -n 1 -P 4 bash -c 'compile "$0" "$1" "$2" "$3"' "$@"
}
failed=0
grep -L --null '^import UIKit' "$programs"/*.swift | check "${macos[@]}" || failed=1
grep -l --null '^import UIKit' "$programs"/*.swift | check "${ios[@]}" || failed=1
[ "$failed" = 0 ] || exit 1
echo "Compiled the samples of $(find "$programs" -name '*.swift' | wc -l | tr -d ' ') programs."
