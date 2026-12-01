#!/bin/zsh
# 编译并打包成 dist/Mac 机况.app（本机自签名，不上架）。
# 用法：scripts/build-app.sh [目录]   给了目录就把打包好的 App 再复制一份过去
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=0.1.0
swift build -c release
APP="dist/Mac 机况.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MacMonitor "$APP/Contents/MacOS/MacMonitor"
# 图标：用 scripts/make-icon.py 画方案 A（用户 2026-11-30 选定），按苹果要求的十个尺寸生成，再合成一个 .icns。
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for n in 16 32 128 256 512; do
  /usr/bin/python3 scripts/make-icon.py A "$ICONSET/icon_${n}x${n}.png" $n
  /usr/bin/python3 scripts/make-icon.py A "$ICONSET/icon_${n}x${n}@2x.png" $((n * 2))
done
/usr/bin/iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>MacMonitor</string>
  <key>CFBundleIdentifier</key><string>local.macmonitor</string>
  <key>CFBundleName</key><string>Mac 机况</string>
  <key>CFBundleDisplayName</key><string>Mac 机况</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
echo "已打包：$APP"
if [[ -n "${1:-}" ]]; then
  DEST="$1"
  mkdir -p "$DEST"
  rm -rf "${DEST:?}/Mac 机况.app"
  cp -R "$APP" "$DEST/"
  echo "已复制到：$DEST/Mac 机况.app"
fi
