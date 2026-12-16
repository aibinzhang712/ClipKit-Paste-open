#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="ClipKit Paste"
EXEC_NAME="ClipKitPaste"
BUILD_DIR="$ROOT_DIR/dist/.artifacts"
BUNDLE_DIR="$BUILD_DIR/${APP_NAME}.app"
STAGE_BUNDLE="$BUILD_DIR/.${APP_NAME}.app.staging.$$"
ICON_SRC="$ROOT_DIR/Resources/AppIcon.icns"

cleanup() {
  rm -rf "$STAGE_BUNDLE"
}
trap cleanup EXIT

cd "$ROOT_DIR"

if [[ ! -f "$ICON_SRC" ]]; then
  echo "ERROR: App icon not found at $ICON_SRC" >&2
  exit 1
fi

echo "==> Building Release binary (macOS 27 native arm64)..."
xcrun swift build -c release

BIN_PATH="$(xcrun swift build -c release --show-bin-path)/${EXEC_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "ERROR: Built executable not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling staging bundle..."
mkdir -p "$BUILD_DIR"
rm -rf "$STAGE_BUNDLE"
mkdir -p "$STAGE_BUNDLE/Contents/MacOS" "$STAGE_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$STAGE_BUNDLE/Contents/MacOS/${EXEC_NAME}"
chmod +x "$STAGE_BUNDLE/Contents/MacOS/${EXEC_NAME}"

# Strip local debug symbols to cut Mach-O __LINKEDIT bloat while preserving UUID & global entry points
echo "==> Stripping local symbols (strip -x)..."
xcrun strip -x "$STAGE_BUNDLE/Contents/MacOS/${EXEC_NAME}"

# Bundle AppIcon.icns and MultiFileIcon.png
cp "$ICON_SRC" "$STAGE_BUNDLE/Contents/Resources/AppIcon.icns"
if [[ -f "$ROOT_DIR/Resources/MultiFileIcon.png" ]]; then
  cp "$ROOT_DIR/Resources/MultiFileIcon.png" "$STAGE_BUNDLE/Contents/Resources/MultiFileIcon.png"
fi

# Bundle curated MIT/CC0 copy sound assets from Resources/Sounds/
SOUNDS_DIR="$ROOT_DIR/Resources/Sounds"
if [[ ! -d "$SOUNDS_DIR" ]]; then
  echo "ERROR: Bundled sounds directory not found at $SOUNDS_DIR" >&2
  exit 1
fi
COPIED_SOUNDS=0
for wav in "$SOUNDS_DIR"/*.wav; do
  if [[ -f "$wav" ]]; then
    cp "$wav" "$STAGE_BUNDLE/Contents/Resources/$(basename "$wav")"
    COPIED_SOUNDS=$((COPIED_SOUNDS + 1))
  fi
done
if [[ "$COPIED_SOUNDS" -lt 9 ]]; then
  echo "ERROR: Expected at least 9 copy-*.wav files in $SOUNDS_DIR, found $COPIED_SOUNDS" >&2
  exit 1
fi

cat > "$STAGE_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>ClipKit Paste</string>
    <key>CFBundleExecutable</key>
    <string>ClipKitPaste</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.aibinzhang.ClipKitPaste</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ClipKit Paste</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.17.3</string>
    <key>CFBundleVersion</key>
    <string>76</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>ClipKit Paste 需要访问桌面中的文件，以便正常预览和粘贴您复制的桌面文件。</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>ClipKit Paste 需要访问文稿文件夹中的文件，以便正常预览和粘贴您复制的文稿文件。</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>ClipKit Paste 需要访问下载文件夹中的文件，以便正常预览和粘贴您复制的下载文件。</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>ClipKit Paste 需要访问外接存储中的文件，以便正常预览和粘贴您复制的文件。</string>
    <key>LSEnvironment</key>
    <dict>
        <key>MallocSpaceEfficient</key>
        <string>1</string>
    </dict>
    <key>LSMinimumSystemVersion</key>
    <string>27.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> Ad-hoc signing & verifying staging bundle..."
codesign --force --deep --identifier "com.aibinzhang.ClipKitPaste" --sign - "$STAGE_BUNDLE"
codesign --verify --verbose "$STAGE_BUNDLE"

# Atomically publish verified bundle (previous good bundle survives if any earlier step failed)
rm -rf "$BUNDLE_DIR"
mv "$STAGE_BUNDLE" "$BUNDLE_DIR"
touch "$BUNDLE_DIR"

BIN_SIZE="$(du -sh "$BUNDLE_DIR/Contents/MacOS/${EXEC_NAME}" | awk '{print $1}')"
echo "✅ Packaged successfully: $BUNDLE_DIR (binary: $BIN_SIZE)"
