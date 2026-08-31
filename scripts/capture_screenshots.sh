#!/bin/bash
# 抓官网/文档用的产品截图。
#
# 关键点：Quork 通过 QUORK_DATA_DIR 指向一个临时数据目录，示例数据由
# scripts/seed_demo_data.py 写进去，**你真实的剪贴板历史不会被读取或修改**；
# 截图模式下也不启动剪贴板监控，不会把当前剪贴板内容记进去。
#
# 用法：scripts/capture_screenshots.sh
# 产物：docs/assets/panel.png / snippets.png / preview.png / settings.png
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=$(pwd)
OUT="$REPO/docs/assets"
DEMO_DIR="/tmp/quork-shots"
APP=$(find ~/Library/Developer/Xcode/DerivedData/MyClip-*/Build/Products/Debug -maxdepth 1 -name "Quork.app" 2>/dev/null | head -1)
if [ -z "$APP" ]; then
    echo "❌ 找不到构建好的 Quork.app，先跑 ./build.sh"
    exit 1
fi
mkdir -p "$OUT"

echo "==> 1. 准备隔离的示例数据 $DEMO_DIR"
rm -rf "$DEMO_DIR"
mkdir -p "$DEMO_DIR/data"
python3 "$REPO/scripts/seed_demo_data.py" "$DEMO_DIR" "$REPO/docs/icon.png"

echo "==> 2. 编译取窗口 id 的小工具"
WINID_SRC="/tmp/quork-winid.swift"
WINID_BIN="/tmp/quork-winid"
cat > "$WINID_SRC" <<'SWIFT'
import CoreGraphics
import Foundation

// 打印指定 pid 在屏幕上的窗口：<窗口id> <宽>x<高>，大的排前面
let pid = Int(CommandLine.arguments[1]) ?? -1
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                      kCGNullWindowID) as? [[String: Any]] ?? []
let windows = list.compactMap { info -> (Int, Int, Int)? in
    guard info[kCGWindowOwnerPID as String] as? Int == pid,
          let number = info[kCGWindowNumber as String] as? Int,
          let bounds = info[kCGWindowBounds as String] as? [String: Any],
          let width = bounds["Width"] as? Double,
          let height = bounds["Height"] as? Double,
          width > 200, height > 200 else { return nil }   // 滤掉状态栏图标等小窗口
    return (number, Int(width), Int(height))
}
for (number, width, height) in windows.sorted(by: { $0.1 * $0.2 > $1.1 * $1.2 }) {
    print("\(number) \(width)x\(height)")
}
SWIFT
swiftc -O "$WINID_SRC" -o "$WINID_BIN"

kill_demo() {
    # 注意 set -e + pipefail：pgrep 没匹配到时返回 1，整条管道必须兜住
    pkill -f "QUORK_DEMO_PANEL" 2>/dev/null || true
    # open --env 启动的进程 argv 里没有变量名，按 app 路径兜底关掉
    { pgrep -f "$APP/Contents/MacOS/Quork" 2>/dev/null || true; } | while read -r p; do
        [ -n "$p" ] && kill "$p" 2>/dev/null || true
    done
    sleep 1
}

capture() {
    local mode="$1" file="$2" extra_wait="${3:-0}"
    echo "==> 抓图 ${file}（QUORK_DEMO_PANEL=${mode}）"
    kill_demo
    # 必须用 open 启动：直接执行二进制的进程不会被 LaunchServices 激活，
    # 窗口不参与合成，screencapture 会报 "could not create image from window"
    open -n --env "QUORK_DEMO_PANEL=$mode" --env "QUORK_DATA_DIR=$DEMO_DIR" "$APP"
    sleep $((3 + extra_wait))
    local pid winline winid
    pid=$(pgrep -n -f "$APP/Contents/MacOS/Quork" || true)
    if [ -z "$pid" ]; then echo "   ⚠️  进程没起来，跳过"; return; fi
    winline=$("$WINID_BIN" "$pid" | head -1 || true)
    winid=$(echo "$winline" | cut -d' ' -f1)
    if [ -z "$winid" ]; then
        echo "   ⚠️  没找到可见窗口，跳过"
    elif screencapture -x -o -l"$winid" "$OUT/$file" 2>/dev/null; then
        echo "   ✅ $file  $(echo "$winline" | cut -d' ' -f2) 逻辑点"
    else
        echo "   ⚠️  screencapture 失败（窗口可能未在屏幕上合成）"
    fi
}

echo "==> 3. 依次抓图"
capture history  panel.png
capture snippets snippets.png
capture preview  preview.png 1
capture settings settings.png

echo "==> 4. 收尾"
kill_demo
rm -rf "$DEMO_DIR" "$WINID_SRC" "$WINID_BIN"
echo "完成，真实历史数据未被触碰。"
ls -lh "$OUT" 2>/dev/null | tail -6
