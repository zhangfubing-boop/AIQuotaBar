#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_APP="$SCRIPT_DIR/AIQuotaBar.app"
DEST_APP="/Applications/AIQuotaBar.app"
PLIST_PATH="$HOME/Library/LaunchAgents/local.aiquotabar.app.plist"

echo "=== 正在安装 AIQuotaBar 到 /Applications ==="

if [ ! -d "$SRC_APP" ]; then
  echo "错误：未找到 $SRC_APP"
  exit 1
fi

echo "1. 停止正在运行的旧版 AIQuotaBar..."
pkill -x AIQuotaBar 2>/dev/null || true
sleep 0.5

echo "2. 复制到 /Applications/AIQuotaBar.app..."
rm -rf "$DEST_APP"
cp -R "$SRC_APP" "$DEST_APP"

echo "3. 配置登录时自动启动 ($PLIST_PATH)..."
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST_PATH" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>local.aiquotabar.app</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-a</string>
        <string>/Applications/AIQuotaBar.app</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
EOF

launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl load "$PLIST_PATH" 2>/dev/null || true

echo "4. 启动 /Applications/AIQuotaBar.app..."
open "$DEST_APP"

echo ""
echo "✅ 安装完成！AIQuotaBar 已安装到应用程序目录并设置好开机自动启动。"
echo "（以后如需取消开机自启，删除 ~/Library/LaunchAgents/local.aiquotabar.app.plist 即可）"
echo ""
read -n 1 -s -r -p "按任意键关闭此窗口..."
