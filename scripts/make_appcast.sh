#!/bin/bash
# 生成/更新 Sparkle appcast.xml（输出在仓库根目录）
#
# 用法：scripts/make_appcast.sh <版本> <build号> <dmg路径>
# 例：  scripts/make_appcast.sh 0.1.0 1 dist/Quork-0.1.0.dmg
#
# 发布后流程：
#   1. scripts/build_dmg.sh 打出 DMG
#   2. 本脚本把该版本条目插进 appcast.xml（EdDSA 私钥在 Keychain 里，generate_keys 已生成）
#   3. GitHub 仓库建好后：
#      - 把下面 GITHUB_REPO 改成真实仓库（同时改 project.yml 的 SUFeedURL）
#      - 新建 tag v<版本> 的 Release，把 DMG 作为附件上传
#      - 提交并 push appcast.xml
#
# Sparkle 命令行工具不在 git 仓库里，首次运行自动下载到 ~/.cache/quork-sparkle-tools
set -euo pipefail

VERSION="${1:?用法: make_appcast.sh <版本> <build号> <dmg路径>}"
BUILD="${2:?缺少 build 号}"
DMG="${3:?缺少 dmg 路径}"

# ↓↓↓ GitHub 仓库建好后改这里（与 project.yml 的 SUFeedURL 保持一致）↓↓↓
GITHUB_REPO="W-Abel-jia/Quork"

SPARKLE_VERSION="2.9.6"
TOOLS_DIR="$HOME/.cache/quork-sparkle-tools"
APPCAST="appcast.xml"

if [ ! -x "$TOOLS_DIR/bin/sign_update" ]; then
    echo "==> 下载 Sparkle $SPARKLE_VERSION 命令行工具"
    mkdir -p "$TOOLS_DIR"
    curl -sL "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" \
        | tar -xJ -C "$TOOLS_DIR"
fi

echo "==> EdDSA 签名 $DMG"
SIG_OUTPUT=$("$TOOLS_DIR/bin/sign_update" "$DMG")
# 输出形如: sparkle:edSignature="..." length="..."
ED_SIG=$(echo "$SIG_OUTPUT" | sed -E 's/.*sparkle:edSignature="([^"]+)".*/\1/')
FILE_LEN=$(echo "$SIG_OUTPUT" | sed -E 's/.*length="([^"]+)".*/\1/')
DMG_NAME=$(basename "$DMG")
DOWNLOAD_URL="https://github.com/$GITHUB_REPO/releases/download/v$VERSION/$DMG_NAME"

echo "==> 写入 $APPCAST 条目: $VERSION ($BUILD)"
VERSION="$VERSION" BUILD="$BUILD" DOWNLOAD_URL="$DOWNLOAD_URL" \
ED_SIG="$ED_SIG" FILE_LEN="$FILE_LEN" python3 - <<'EOF'
import os, re, email.utils, time

version = os.environ["VERSION"]
build = os.environ["BUILD"]
url = os.environ["DOWNLOAD_URL"]
sig = os.environ["ED_SIG"]
length = os.environ["FILE_LEN"]
path = "appcast.xml"

HEADER = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Quork 更新</title>
"""
FOOTER = """  </channel>
</rss>
"""

item = f"""    <item>
      <title>{version}</title>
      <pubDate>{email.utils.formatdate(time.time(), localtime=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <enclosure url="{url}" sparkle:edSignature="{sig}" length="{length}" type="application/octet-stream"/>
    </item>
"""

if os.path.exists(path):
    xml = open(path, encoding="utf-8").read()
    # 同版本条目直接替换，避免重复
    xml = re.sub(
        rf'    <item>\s*\n      <title>{re.escape(version)}</title>.*?</item>\n',
        "", xml, flags=re.DOTALL)
    xml = xml.replace("<title>Quork 更新</title>\n", "<title>Quork 更新</title>\n" + item, 1)
else:
    xml = HEADER + item + FOOTER

open(path, "w", encoding="utf-8").write(xml)
print(f"    已写入: {path}")
EOF

echo "==> 完成。记得随版本一起提交并 push $APPCAST"
