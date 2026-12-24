#!/bin/bash
# Quork 打包脚本：Release 构建 + ad-hoc 签名 + 生成 DMG
set -euo pipefail

set -x
echo "==> 1. Release 构建"
xcodebuild -project MyClip.xcodeproj -scheme Quork \
  -configuration Release \
  -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  build 2>&1 | tail -10

# 定位 Built app（DerivedData 名可能跟 target 名不同步，用 find 兜底）
APP_PATH=$(find ~/Library/Developer/Xcode/DerivedData -maxdepth 5 -name "Quork.app" -path "*/Release/*" 2>/dev/null | head -1)
if [ -z "$APP_PATH" ]; then
  echo "❌ 找不到 Release 构建的 Quork.app"
  exit 1
fi

if [ -d "$APP_PATH" ]; then
  echo "✅ 构建完成: $APP_PATH"
fi
echo

echo "==> 2. 复制到 dist/"
DIST_DIR="dist"
mkdir -p "$DIST_DIR"
rm -rf "$DIST_DIR/Quork.app"
cp -R "$APP_PATH" "$DIST_DIR/"
APP="$DIST_DIR/Quork.app"

echo "==> 3. ad-hoc 签名（固定 DR，跨重装保持 TCC 授权）"
bash scripts/sign_adhoc.sh "$APP"

echo "==> 4. 验证签名"
codesign --verify --verbose=4 "$APP" 2>&1 | tail -10

echo "==> 5. 准备 DMG 暂存目录（app + Applications 软链接）"
STAGING="$DIST_DIR/dmg-staging"
rm -rf "$STAGING"
mkdir -p "$STAGING"
cp -R "$DIST_DIR/Quork.app" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

echo "==> 6. 生成 DMG"
VERSION=$(awk -F'"' '/MARKETING_VERSION:/ { print $2; exit }' project.yml)
DMG="$DIST_DIR/Quork-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Quork" -srcfolder "$STAGING" \
  -ov -format UDZO "$DMG"

echo "==> 7. 清理暂存"
rm -rf "$STAGING"

echo "==> 8. 完成"
ls -lh "$DMG"
echo "DMG 位置: $(pwd)/$DMG"
