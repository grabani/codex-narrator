#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h}"
OUTPUT_DIR="$PROJECT_DIR/outputs"
APP_BUNDLE="$OUTPUT_DIR/Codex Narrator.app"
ARCHIVE="$OUTPUT_DIR/Codex-Narrator.zip"

cd "$PROJECT_DIR"
swift test
swift build -c release

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp ".build/release/CodexNarrator" "$APP_BUNDLE/Contents/MacOS/CodexNarrator"
cp "Info.plist" "$APP_BUNDLE/Contents/Info.plist"

codesign \
    --force \
    --deep \
    --sign - \
    --requirements '=designated => identifier "com.local.CodexNarrator"' \
    "$APP_BUNDLE"

rm -f "$ARCHIVE"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ARCHIVE"

echo "$APP_BUNDLE"
echo "$ARCHIVE"
