#!/bin/zsh
# Test, build and install to ~/Applications/hogwatch.app. The old copy is replaced only if everything succeeds.
set -e
cd "${0:A:h}"
APP=~/Applications/hogwatch.app
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
NEW="$TMP/hogwatch.app"
mkdir -p "$NEW/Contents/MacOS" ~/Applications
cp Info.plist "$NEW/Contents/"
swiftc -swift-version 5 -parse-as-library Settings.swift Core.swift test.swift -o "$TMP/test" &
TEST_BUILD=$!
swiftc -O -swift-version 5 main.swift Settings.swift Core.swift Readers.swift Sampler.swift Identity.swift Panel.swift -o "$NEW/Contents/MacOS/hogwatch"
wait $TEST_BUILD
"$TMP/test"
codesign --force --sign - "$NEW"
rm -rf "$APP"
mv "$NEW" "$APP"
echo "Installed: $APP"
if pgrep -xq hogwatch; then
    echo "Note: the old version is still running. Quit it from its panel and open it again."
fi
