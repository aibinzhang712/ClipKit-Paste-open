#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="ClipKit Paste"
VOL_NAME="ClipKit Paste"
BUNDLE_DIR="$ROOT_DIR/dist/.artifacts/${APP_NAME}.app"
ICON_SRC="$ROOT_DIR/Resources/AppIcon.icns"

SKIP_BUILD=0
for arg in "$@"; do
  if [[ "$arg" == "--skip-build" ]]; then
    SKIP_BUILD=1
  fi
done

cd "$ROOT_DIR"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  "$ROOT_DIR/scripts/build_app.sh"
fi

if [[ ! -d "$BUNDLE_DIR" ]]; then
  echo "ERROR: App bundle not found at $BUNDLE_DIR" >&2
  exit 1
fi

if [[ ! -f "$ICON_SRC" ]]; then
  echo "ERROR: AppIcon.icns not found at $ICON_SRC" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$BUNDLE_DIR/Contents/Info.plist")"
DMG_PATH="$ROOT_DIR/dist/ClipKit-Paste-${VERSION}.dmg"

WORK_DIR="$(mktemp -d)"
STAGE_DIR="$WORK_DIR/stage"
RW_DMG="$WORK_DIR/rw.dmg"
DEV_NAME=""
MOUNT_DIR=""

cleanup() {
  if [[ -n "$DEV_NAME" ]]; then
    hdiutil detach "$DEV_NAME" -quiet >/dev/null 2>&1 || hdiutil detach "$DEV_NAME" -force >/dev/null 2>&1 || true
  elif [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

# Detach any stale volume with the same name
if [[ -d "/Volumes/${VOL_NAME}" ]]; then
  hdiutil detach "/Volumes/${VOL_NAME}" -force >/dev/null 2>&1 || true
fi

echo "==> Generating Retina DMG installer background (660x420 @1x/@2x)..."
mkdir -p "$STAGE_DIR/.background"

xcrun swift - "$WORK_DIR/bg_1x.png" "$WORK_DIR/bg_2x.png" "$VERSION" << 'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 4 else { exit(1) }
let out1x = URL(fileURLWithPath: args[1])
let out2x = URL(fileURLWithPath: args[2])
let version = args[3]

func renderBackground(scale: CGFloat, to url: URL) {
    let width: CGFloat = 660
    let height: CGFloat = 420
    let pxW = Int(width * scale)
    let pxH = Int(height * scale)

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to create bitmap rep")
    }
    rep.size = NSSize(width: width, height: height)

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create graphics context")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let cg = nsCtx.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.setAllowsFontSmoothing(true)
    cg.setShouldSmoothFonts(true)

    let cs = CGColorSpaceCreateDeviceRGB()

    // Soft light frosted gradient background matching the white & cobalt icon
    let gradColors = [
        CGColor(colorSpace: cs, components: [0.973, 0.980, 0.992, 1.0])!, // #F8FAFD top
        CGColor(colorSpace: cs, components: [0.925, 0.949, 0.984, 1.0])!  // #ECF2FB bottom
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
            grad,
            start: CGPoint(x: 0, y: height),
            end: CGPoint(x: 0, y: 0),
            options: []
        )
    }

    // Subtle radial ambient glow behind center area
    let glowColors = [
        CGColor(colorSpace: cs, components: [0.114, 0.388, 0.929, 0.065])!,
        CGColor(colorSpace: cs, components: [0.114, 0.388, 0.929, 0.0])!
    ] as CFArray
    if let radial = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0]) {
        cg.drawRadialGradient(
            radial,
            startCenter: CGPoint(x: width * 0.5, y: height * 0.52),
            startRadius: 10,
            endCenter: CGPoint(x: width * 0.5, y: height * 0.52),
            endRadius: 270,
            options: []
        )
    }

    // Header title & subtitle (CG coordinates: y=0 at bottom, y=420 at top)
    let para = NSMutableParagraphStyle()
    para.alignment = .center

    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
        .foregroundColor: NSColor(srgbRed: 0.10, green: 0.15, blue: 0.24, alpha: 1.0),
        .paragraphStyle: para
    ]
    ("ClipKit Paste" as NSString).draw(
        in: NSRect(x: 40, y: 356, width: width - 80, height: 30),
        withAttributes: titleAttrs
    )

    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.36, green: 0.43, blue: 0.53, alpha: 1.0),
        .paragraphStyle: para
    ]
    ("将左侧应用图标拖入右侧 Applications 文件夹即可完成安装" as NSString).draw(
        in: NSRect(x: 40, y: 332, width: width - 80, height: 22),
        withAttributes: subAttrs
    )

    // Center frosted pill with crisp cobalt arrow between App (x=185) and Applications (x=475)
    // Finder icon y=205 from top => CG y = 420 - 205 = 215
    let centerX: CGFloat = 330
    let centerY: CGFloat = 215

    let pillRect = CGRect(x: centerX - 30, y: centerY - 22, width: 60, height: 44)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 22, cornerHeight: 22, transform: nil)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: CGColor(colorSpace: cs, components: [0.114, 0.388, 0.929, 0.14])!)
    cg.setFillColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.88])!)
    cg.addPath(pillPath)
    cg.fillPath()
    cg.restoreGState()

    cg.setStrokeColor(CGColor(colorSpace: cs, components: [0.114, 0.388, 0.929, 0.16])!)
    cg.setLineWidth(1.0)
    cg.addPath(pillPath)
    cg.strokePath()

    // Right arrow inside pill
    cg.setStrokeColor(CGColor(colorSpace: cs, components: [0.114, 0.388, 0.929, 0.95])!)
    cg.setLineWidth(2.6)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.beginPath()
    cg.move(to: CGPoint(x: centerX - 11, y: centerY))
    cg.addLine(to: CGPoint(x: centerX + 10, y: centerY))
    cg.move(to: CGPoint(x: centerX + 3, y: centerY + 7))
    cg.addLine(to: CGPoint(x: centerX + 11, y: centerY))
    cg.addLine(to: CGPoint(x: centerX + 3, y: centerY - 7))
    cg.strokePath()

    // Subtle footer version caption
    let footAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.48, green: 0.54, blue: 0.63, alpha: 0.85),
        .paragraphStyle: para
    ]
    ("v\(version) · macOS Native Clipboard Manager" as NSString).draw(
        in: NSRect(x: 40, y: 24, width: width - 80, height: 18),
        withAttributes: footAttrs
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    try! png.write(to: url, options: .atomic)
}

renderBackground(scale: 1.0, to: out1x)
renderBackground(scale: 2.0, to: out2x)
SWIFT

/usr/bin/tiffutil -cathidpicheck "$WORK_DIR/bg_1x.png" "$WORK_DIR/bg_2x.png" -out "$STAGE_DIR/.background/background.tiff"

echo "==> Staging DMG contents..."
ditto "$BUNDLE_DIR" "$STAGE_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGE_DIR/Applications"
cp "$ICON_SRC" "$STAGE_DIR/.VolumeIcon.icns"

echo "==> Creating temporary read-write disk image..."
hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDRW \
  "$RW_DMG" >/dev/null

ATTACH_PLIST="$WORK_DIR/attach.plist"
hdiutil attach -readwrite -noverify -noautoopen -plist "$RW_DMG" > "$ATTACH_PLIST"
PARSED="$(python3 - "$ATTACH_PLIST" << 'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)
dev = ""
mnt = ""
for ent in data.get("system-entities", []):
    if not dev and ent.get("dev-entry"):
        dev = ent["dev-entry"]
    if ent.get("mount-point"):
        mnt = ent["mount-point"]
        if ent.get("dev-entry"):
            dev = ent["dev-entry"]
        break
print(f"{dev}\t{mnt}")
PY
)"
DEV_NAME="$(printf '%s' "$PARSED" | cut -f1)"
MOUNT_DIR="$(printf '%s' "$PARSED" | cut -f2)"

if [[ -z "$DEV_NAME" || -z "$MOUNT_DIR" ]]; then
  echo "ERROR: Failed to parse mounted DMG device/path from plist" >&2
  exit 1
fi
MOUNTED_VOL_NAME="$(basename "$MOUNT_DIR")"

echo "==> Applying custom volume icon & Finder window layout on $MOUNT_DIR..."
/usr/bin/SetFile -a C "$MOUNT_DIR" || true
chflags hidden "$MOUNT_DIR/.background" "$MOUNT_DIR/.VolumeIcon.icns" || true

# Apply Finder icon view layout with a 15s timeout so headless/restricted environments never hang
python3 - "$MOUNTED_VOL_NAME" "$APP_NAME" << 'PY' || echo "⚠️  Finder layout customization skipped (DMG contents still complete)."
import subprocess, sys

vol_name = sys.argv[1]
app_name = sys.argv[2]

script = f'''
tell application "Finder"
    tell disk "{vol_name}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {{200, 160, 860, 580}}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.tiff"
        set position of item "{app_name}.app" of container window to {{185, 205}}
        set position of item "Applications" of container window to {{475, 205}}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
'''

try:
    subprocess.run(["osascript", "-e", script], check=True, timeout=15)
except Exception as e:
    print(f"Finder layout warning: {e}", file=sys.stderr)
    sys.exit(1)
PY

rm -rf "$MOUNT_DIR/.fseventsd" "$MOUNT_DIR/.Trashes" 2>/dev/null || true
sync
sleep 0.5

hdiutil detach "$DEV_NAME" -quiet || hdiutil detach "$DEV_NAME" -force
DEV_NAME=""
MOUNT_DIR=""

echo "==> Compressing to formal read-only UDZO DMG..."
STAGED_DMG="$WORK_DIR/final.dmg"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$STAGED_DMG" >/dev/null

echo "==> Signing and verifying DMG..."
codesign --force --identifier "com.aibinzhang.ClipKitPaste.dmg" --sign - "$STAGED_DMG"
codesign --verify --verbose "$STAGED_DMG"
hdiutil verify "$STAGED_DMG"

# Atomically publish verified DMG (never overwrites previous valid DMG if conversion/signing fails)
mv -f "$STAGED_DMG" "$DMG_PATH"

DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"
echo "✅ Formal DMG packaged successfully: $DMG_PATH ($DMG_SIZE)"
