#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="GhostMac"
VERSION="${GHOSTMAC_VERSION:-0.2.0}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
CONTENTS="$APP_BUNDLE/Contents"

echo "[1/4] Building ${APP_NAME} (Swift Release)..."
(cd "$ROOT_DIR/feeder" && swift build -c release --product GhostMac)
BIN="$ROOT_DIR/feeder/.build/release/GhostMac"

echo "[2/4] Assembling ${APP_NAME}.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN" "$CONTENTS/MacOS/$APP_NAME"
chmod +x "$CONTENTS/MacOS/$APP_NAME"

cat << PLIST > "$CONTENTS/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>GhostMac</string>
    <key>CFBundleDisplayName</key>
    <string>GhostMac</string>
    <key>CFBundleIdentifier</key>
    <string>dev.ghostmac.app</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleExecutable</key>
    <string>GhostMac</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
PLIST

echo "[3/4] Generating AppIcon.icns..."
ICONSET="$ROOT_DIR/tmp/GhostMac.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
swift - << 'SWIFT' "$ICONSET/icon_512x512@2x.png"
import AppKit
let outPath = CommandLine.arguments[1]
let size = NSSize(width: 1024, height: 1024)
let img = NSImage(size: size)
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// Squircle background with deep glass-blue gradient
let bgRect = CGRect(x: 64, y: 64, width: 896, height: 896)
let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 200, cornerHeight: 200, transform: nil)
ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()
let cs = CGColorSpaceCreateDeviceRGB()
let grad = CGGradient(colorsSpace: cs, colors: [
    CGColor(red: 0.08, green: 0.16, blue: 0.34, alpha: 1.0),
    CGColor(red: 0.15, green: 0.42, blue: 0.88, alpha: 1.0),
    CGColor(red: 0.06, green: 0.10, blue: 0.22, alpha: 1.0)
] as CFArray, locations: [0.0, 0.55, 1.0])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 120, y: 960), end: CGPoint(x: 900, y: 64), options: [])
ctx.restoreGState()

// Glass specular rim
ctx.addPath(bgPath)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.45))
ctx.setLineWidth(14)
ctx.strokePath()

// Inner frosted display screen
let scrRect = CGRect(x: 184, y: 264, width: 656, height: 472)
let scrPath = CGPath(roundedRect: scrRect, cornerWidth: 44, cornerHeight: 44, transform: nil)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
ctx.addPath(scrPath); ctx.fillPath()
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.65))
ctx.setLineWidth(10)
ctx.addPath(scrPath); ctx.strokePath()

// Dynamic Island pill at top of screen
let islRect = CGRect(x: 432, y: 676, width: 160, height: 34)
let islPath = CGPath(roundedRect: islRect, cornerWidth: 17, cornerHeight: 17, transform: nil)
ctx.setFillColor(CGColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 0.95))
ctx.addPath(islPath); ctx.fillPath()

// Stand base
let standRect = CGRect(x: 372, y: 184, width: 280, height: 36)
let standPath = CGPath(roundedRect: standRect, cornerWidth: 18, cornerHeight: 18, transform: nil)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.55))
ctx.addPath(standPath); ctx.fillPath()

img.unlockFocus()
if let tiff = img.tiffRepresentation,
   let rep = NSBitmapImageRep(data: tiff),
   let png = rep.representation(using: .png, properties: [:]) {
    try png.write(to: URL(fileURLWithPath: outPath))
}
SWIFT

for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  dbl=$((sz * 2))
  if [ $dbl -le 1024 ]; then
    sips -z $dbl $dbl "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  fi
done
iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"
rm -rf "$ICONSET"

echo "[4/4] Codesigning ${APP_NAME}.app..."
codesign -s - --force --deep "$APP_BUNDLE"
ls -lh "$CONTENTS/MacOS/$APP_NAME" "$CONTENTS/Resources/AppIcon.icns"
echo "APP_READY=$APP_BUNDLE"
