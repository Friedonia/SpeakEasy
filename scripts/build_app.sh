#!/usr/bin/env zsh
set -euo pipefail
export COPYFILE_DISABLE=1

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/SpeakEasy.app"
APPS_BUNDLE="/Applications/SpeakEasy.app"
CONTENTS_DIR="$APPS_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building SpeakEasy (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/SpeakEasy"

echo "==> Assembling and signing $APPS_BUNDLE..."
rm -rf "$APPS_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/SpeakEasy"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

if command -v python3 >/dev/null 2>&1 && python3 -c "import PIL" >/dev/null 2>&1; then
    python3 "$ROOT_DIR/scripts/generate_icon.py" "$RESOURCES_DIR/AppIcon.icns"
    rm -rf "$RESOURCES_DIR/AppIcon.iconset"
fi

find "$APPS_BUNDLE" -name '._*' -delete
xattr -cr "$APPS_BUNDLE"
codesign --force --deep --sign - "$APPS_BUNDLE"
touch "$APPS_BUNDLE"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APPS_BUNDLE" >/dev/null 2>&1 || true

echo "==> Syncing bundle to $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
ditto --norsrc --noextattr "$APPS_BUNDLE" "$APP_BUNDLE"
touch "$APP_BUNDLE"

echo "==> Done: $APPS_BUNDLE (and $APP_BUNDLE)"
