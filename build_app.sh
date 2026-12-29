#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h}"
OUTPUT_DIR="$PROJECT_DIR/outputs"
APP_BUNDLE="$OUTPUT_DIR/Codex Narrator.app"
ARCHIVE="$OUTPUT_DIR/Codex-Narrator.zip"
INSTALLED_APP="/Applications/Codex Narrator.app"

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

# Stage and verify the new copy before replacing the app used at login.
INSTALL_STAGING="$(mktemp -d /Applications/.CodexNarrator.XXXXXX)"
cleanup_install() {
    if [[ -e "$INSTALL_STAGING/previous.app" && ! -e "$INSTALLED_APP" ]]; then
        mv "$INSTALL_STAGING/previous.app" "$INSTALLED_APP"
    fi
    rm -rf "$INSTALL_STAGING"
}
trap cleanup_install EXIT
ditto "$APP_BUNDLE" "$INSTALL_STAGING/Codex Narrator.app"
codesign --verify --deep --strict "$INSTALL_STAGING/Codex Narrator.app"
if [[ -e "$INSTALLED_APP" ]]; then
    mv "$INSTALLED_APP" "$INSTALL_STAGING/previous.app"
fi
mv "$INSTALL_STAGING/Codex Narrator.app" "$INSTALLED_APP"

# Stop any running copy before opening the newly installed app.
if pgrep -u "$UID" -x CodexNarrator >/dev/null; then
    pkill -TERM -u "$UID" -x CodexNarrator
    for attempt in {1..50}; do
        if ! pgrep -u "$UID" -x CodexNarrator >/dev/null; then
            break
        fi
        sleep 0.1
    done
    if pgrep -u "$UID" -x CodexNarrator >/dev/null; then
        echo "Codex Narrator did not stop; the new build is installed but could not be restarted." >&2
        exit 1
    fi
fi
open -g "$INSTALLED_APP"

echo "$APP_BUNDLE"
echo "$ARCHIVE"
echo "Installed: $INSTALLED_APP (used by the login LaunchAgent)"
echo "Started the installed Codex Narrator."
