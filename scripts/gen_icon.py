#!/usr/bin/env python3
"""生成 Quork App Icon 各尺寸 PNG。
设计：深色渐变背景圆角矩形 + 大写 Q 字母 + "短水平线"暗示剪贴板。
"""
import subprocess
import sys
from pathlib import Path

# 用 PIL/Pillow 生成
try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    subprocess.run([sys.executable, "-m", "pip", "install", "Pillow"], check=True)
    from PIL import Image, ImageDraw, ImageFont

ICONSET = Path("MyClip/Resources/Assets.xcassets/AppIcon.appiconset")
ICONSET.mkdir(parents=True, exist_ok=True)

# 配色（深色 QT 感）
BG_TOP = (45, 45, 60)       # 深蓝灰
BG_BOTTOM = (25, 25, 35)   # 更深
Q_COLOR = (255, 255, 255)  # 纯白 Q
TAIL_COLOR = (255, 180, 90)  # Q 尾巴橙色点缀，象征剪贴板动作

# macOS App Icon 圆角矩形（比例 0.2235 倒角）
CORNER_RATIO = 0.2235

import math


def make_icon(size: int) -> Image.Image:
    """生成 size×size 的主图。"""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    # 圆角矩形做底
    radius = int(size * CORNER_RATIO)
    # 填深色渐变（简单从上到下插值）
    for y in range(size):
        ratio = y / size
        r = int(BG_TOP[0] + (BG_BOTTOM[0] - BG_TOP[0]) * ratio)
        g = int(BG_TOP[1] + (BG_BOTTOM[1] - BG_TOP[1]) * ratio)
        b = int(BG_TOP[2] + (BG_BOTTOM[2] - BG_TOP[2]) * ratio)
        # 只在圆角内绘制
        draw.line([(0, y), (size, y)], fill=(r, g, b, 0))

    # 先画一个圆角矩形 mask
    mask = Image.new("L", (size, size), 0)
    maskDraw = ImageDraw.Draw(mask)
    maskDraw.rounded_rectangle([0, 0, size - 1, size - 1], radius=radius, fill=255)

    # 把渐变的彩色图通过 mask 合到 img
    bg = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    bgDraw = ImageDraw.Draw(bg)
    for y in range(size):
        ratio = y / size
        r = int(BG_TOP[0] + (BG_BOTTOM[0] - BG_TOP[0]) * ratio)
        g = int(BG_TOP[1] + (BG_BOTTOM[1] - BG_TOP[1]) * ratio)
        b = int(BG_TOP[2] + (BG_BOTTOM[2] - BG_TOP[2]) * ratio)
        bgDraw.line([(0, y), (size, y)], fill=(r, g, b, 255))
    img.paste(bg, (0, 0), mask)

    draw = ImageDraw.Draw(img)

    # 输出大写 Q（用 system serif 字体或 fallback 默认）
    # 中心居中，字号为 size 的 60%
    q_size = int(size * 0.72)
    # macOS 上找 Helvetica 发音更圆润；用 Times走衬线更复古
    font_paths = [
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/SFNSMono.ttf",
        "/System/Library/Fonts/SFNS.ttf",
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
        "/Library/Fonts/Arial Bold.ttf",
    ]
    font = None
    for fp in font_paths:
        if Path(fp).exists():
            try:
                font = ImageFont.truetype(fp, q_size)
                break
            except Exception:
                continue
    if font is None:
        font = ImageFont.load_default()

    # 计算文本bbox
    bbox = draw.textbbox((0, 0), "Q", font=font)
    w = bbox[2] - bbox[0]
    h = bbox[3] - bbox[1]
    # 居中略偏上
    x = (size - w) // 2 - bbox[0]
    y = (size - h) // 2 - bbox[1] - int(size * 0.02)
    draw.text((x, y), "Q", font=font, fill=Q_COLOR + (255,))

    # 在 Q 的右下"尾巴"位置加一条小横线作为剪贴板暗示
    # 用橙色亮点：位置约在 75%-90% 高度，宽度约 35%
    line_y = int(size * 0.78)
    line_x0 = int(size * 0.55)
    line_x1 = int(size * 0.82)
    line_w = max(2, int(size * 0.04))
    draw.line([(line_x0, line_y), (line_x1, line_y)],
              fill=TAIL_COLOR + (255,), width=line_w)

    return img


# macOS App Icon 标准尺寸
SIZES = [
    (16, 32),    # 16@1x, 16@2x
    (32, 64),    # 32@1x, 32@2x
    (128, 256),  # 128@1x, 128@2x
    (256, 512),  # 256@1x, 256@2x
    (512, 1024), # 512@1x, 512@2x
]

# Contents.json 引用的文件名构建
contents_images = []

for base, doubled in SIZES:
    for scale, actual in [("1x", base), ("2x", doubled)]:
        fname = f"icon_{base}x{base}_{scale}.png"
        img = make_icon(actual)
        img.save(ICONSET / fname, "PNG")
        size_str = f"{base}x{base}"
        contents_images.append({
            "filename": fname,
            "idiom": "mac",
            "scale": scale,
            "size": size_str,
        })

# 写 Contents.json
contents = {
    "images": contents_images,
    "info": {
        "author": "xcode",
        "version": 1
    }
}

import json
with open(ICONSET / "Contents.json", "w") as f:
    json.dump(contents, f, indent=2)

print(f"✅ 生成 {len(contents_images)} 个图标到 {ICONSET}")
print(f"   尺寸: {[img['size'] for img in contents_images]}")