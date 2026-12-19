#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="AIQuotaBar"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
MACOS_DIR="$APP_BUNDLE/Contents/MacOS"
RESOURCES_DIR="$APP_BUNDLE/Contents/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "1. 生成专属 Retina 应用图标 (AppIcon.icns)..."
swift "$ROOT_DIR/make_icon.swift" "$RESOURCES_DIR/AppIcon.icns"

echo "2. 编译 $APP_NAME v1.3.4 正式版 (arm64 原生 SwiftUI + IOKit)..."
swiftc \
  -O \
  -target arm64-apple-macosx14.0 \
  -framework AppKit \
  -framework SwiftUI \
  -framework Combine \
  -framework WebKit \
  -framework ServiceManagement \
  -framework IOKit \
  "$ROOT_DIR/Sources/NetworkMonitor.swift" \
  "$ROOT_DIR/Sources/SystemMonitor.swift" \
  "$ROOT_DIR/Sources/UsageHistoryStore.swift" \
  "$ROOT_DIR/Sources/QuotaFetchers.swift" \
  "$ROOT_DIR/Sources/GeminiWebSession.swift" \
  "$ROOT_DIR/Sources/AntigravityWebSession.swift" \
  "$ROOT_DIR/Sources/WorkBuddyWebSession.swift" \
  "$ROOT_DIR/Sources/QuotaStore.swift" \
  "$ROOT_DIR/Sources/PopoverView.swift" \
  "$ROOT_DIR/Sources/main.swift" \
  -o "$MACOS_DIR/$APP_NAME"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>AIQuotaBar</string>
    <key>CFBundleDisplayName</key>
    <string>AIQuotaBar</string>
    <key>CFBundleIdentifier</key>
    <string>local.aiquotabar.app</string>
    <key>CFBundleVersion</key>
    <string>17</string>
    <key>CFBundleShortVersionString</key>
    <string>1.3.4</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>AIQuotaBar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "3. 进行本地签名..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "打包完成（v1.3.4 正式版）：$APP_BUNDLE"
