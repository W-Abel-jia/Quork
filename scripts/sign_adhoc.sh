#!/bin/bash
# 稳定的 ad-hoc 签名脚本
#
# 默认 ad-hoc 签名的指定要求(DR)是 cdhash：每次重编译 cdhash 都变，TCC 旧授权
# 记录就不匹配新二进制，出现"系统设置里开关是开的，AXIsProcessTrusted 却为 false"。
# 这里把 DR 固定为 identifier "com.quork.app"，重装/重打包后只要保留这条新记录，
# 授权就能跨版本延续（macOS 升级等仍由系统自行管理）。
set -euo pipefail

APP="${1:?用法: sign_adhoc.sh <Quork.app 路径>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENTITLEMENTS="$ROOT/MyClip/Resources/MyClip.entitlements"

REQ_FILE="$(mktemp -t quork-requirements).txt"
trap 'rm -f "$REQ_FILE"' EXIT
printf 'designated => identifier "com.quork.app"\n' > "$REQ_FILE"

# 两遍签名：先 --deep 签内层框架/XPC（保留 runtime），再单独签外层 bundle。
# 若把自定义 -r 和 --entitlements 直接配 --deep 用，会错误套到 Sparkle 内层组件上。
codesign --force --deep --sign - --options runtime "$APP"
codesign --force --sign - --options runtime --entitlements "$ENTITLEMENTS" -r "$REQ_FILE" "$APP"
codesign --verify --deep --strict "$APP"
