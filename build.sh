#!/bin/bash
# MyClip 构建脚本：生成 Xcode 工程 + 编译
set -e

cd "$(dirname "$0")"

echo "==> 生成 Xcode 工程..."
xcodegen generate

echo "==> 解析 SPM 依赖..."
xcodebuild -project MyClip.xcodeproj -scheme Quork -resolvePackageDependencies

# Workaround: Xcode 26 命令行编译 #Preview 宏找不到插件，patch 掉第三方库的 Preview 块
RECORDER=$(xcodebuild -project MyClip.xcodeproj -scheme Quork -showBuildSettings 2>/dev/null | grep -m1 'BUILT_PRODUCTS_DIR' | cut -d= -f2 | xargs | sed 's|/Build/Products.*||')/SourcePackages/checkouts/KeyboardShortcuts/Sources/KeyboardShortcuts/Recorder.swift
DERIVED=$(dirname "$(dirname "$(dirname "$RECORDER")")")
RECORDER_FILE="$DERIVED/SourcePackages/checkouts/KeyboardShortcuts/Sources/KeyboardShortcuts/Recorder.swift"

if [ -f "$RECORDER_FILE" ] && grep -q '^#Preview {' "$RECORDER_FILE" 2>/dev/null; then
    echo "==> Patch: 移除 KeyboardShortcuts #Preview 块（CLI 兼容）..."
    sed -i '' '/^#Preview {/,/^}$/d' "$RECORDER_FILE"
fi

echo "==> 编译 (Debug)..."
xcodebuild -project MyClip.xcodeproj -scheme Quork -configuration Debug build \
  -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO 2>&1 | tail -30

echo ""
echo "==> 完成"
echo "用 Xcode 打开: open MyClip.xcodeproj"

# Debug 包也固定 DR，避免和 /Applications 正式包互相顶掉辅助功能授权记录
DEBUG_APP=$(find ~/Library/Developer/Xcode/DerivedData -maxdepth 5 -name "Quork.app" -path "*/Debug/*" 2>/dev/null | head -1)
if [ -n "$DEBUG_APP" ] && [ -d "$DEBUG_APP" ]; then
  bash scripts/sign_adhoc.sh "$DEBUG_APP" && echo "已签名稳定 DR: $DEBUG_APP"
fi

if [ "${QUORK_RESET_TCC}" = "1" ]; then
    # tccutil 按 bundle id 生效，会连带清掉 /Applications 里正式副本的授权，
    # 所以默认不做；只有确实要重现"首次授权"流程时才 QUORK_RESET_TCC=1 ./build.sh
    echo "==> 重置辅助功能权限（QUORK_RESET_TCC=1）..."
    tccutil reset Accessibility com.quork.app 2>/dev/null || true
    echo "下次运行 app 时会重新弹授权框"
fi

echo "或直接运行: open \$(find ~/Library/Developer/Xcode/DerivedData/MyClip-* -name Quork.app -path '*/Build/Products/Debug/*' | head -1)"
