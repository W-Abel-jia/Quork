#!/usr/bin/env python3
"""生成官网/社交分享用的 OG 图（1200×630）。

用法：python3 scripts/make_og_image.py
产物：docs/assets/og.png

两个坑：
1. PIL 不做字体回退。PingFang 在新版 macOS 上不在 /System/Library/Fonts，
   而在 AssetsV2 里，找不到就会退到 Songti（衬线），中文标题会变成宋体。
2. ⌘ (U+2318) 在 PingFang 里没有字形，会渲染成豆腐块，必须用 Menlo 之类补画。
"""
import glob
import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICON = os.path.join(ROOT, "docs", "icon.png")
OUT = os.path.join(ROOT, "docs", "assets", "og.png")

W, H = 1200, 630
BG_TOP = (18, 18, 23)
BG_BOTTOM = (30, 33, 43)
TEXT = (245, 245, 247)
DIM = (163, 167, 178)
ACCENT = (41, 151, 255)

# PingFang SC 在 ttc 里的 face index：3 = Regular，7 = Medium
_PINGFANG = next(iter(glob.glob(
    "/System/Library/AssetsV2/com_apple_MobileAsset_Font8/*/AssetData/PingFang.ttc")), None)
_CJK_FALLBACK = "/System/Library/Fonts/Hiragino Sans GB.ttc"
_SYMBOL_FONT = "/System/Library/Fonts/Menlo.ttc"


def font(size, medium=False):
    if _PINGFANG:
        return ImageFont.truetype(_PINGFANG, size, index=7 if medium else 3)
    if os.path.exists(_CJK_FALLBACK):
        return ImageFont.truetype(_CJK_FALLBACK, size, index=2 if medium else 0)
    return ImageFont.load_default()


def symbol_font(size):
    return ImageFont.truetype(_SYMBOL_FONT, size, index=0)


def draw_mixed(draw, xy, text, size, fill, medium=False):
    """逐段绘制：⌘⇧⏎ 这类符号用 Menlo，其余用 PingFang。"""
    base, sym = font(size, medium), symbol_font(size)
    x, y = xy
    for char in text:
        f = sym if char in "⌘⇧⏎⌥⌃" else base
        draw.text((x, y), char, font=f, fill=fill)
        x += draw.textlength(char, font=f)
    return x


img = Image.new("RGB", (W, H), BG_TOP)
draw = ImageDraw.Draw(img)

for y in range(H):
    ratio = y / H
    draw.line([(0, y), (W, y)],
              fill=tuple(int(BG_TOP[i] + (BG_BOTTOM[i] - BG_TOP[i]) * ratio) for i in range(3)))

# 右下角淡蓝光晕，做一点层次又不抢主体（必须高斯模糊，否则圆的硬边很难看）
glow = Image.new("RGB", (W, H), (0, 0, 0))
ImageDraw.Draw(glow).ellipse([W - 520, H - 300, W + 260, H + 480], fill=(20, 58, 104))
glow = glow.filter(ImageFilter.GaussianBlur(90))
img = Image.blend(img, glow, 0.3)
draw = ImageDraw.Draw(img)

if os.path.exists(ICON):
    icon = Image.open(ICON).convert("RGBA").resize((124, 124), Image.LANCZOS)
    img.paste(icon, (84, 92), icon)

draw.text((232, 108), "Quork", font=font(44, medium=True), fill=TEXT)
draw.text((234, 166), "macOS 剪贴板 + 访达增强", font=font(21), fill=DIM)

draw.text((84, 276), "让访达终于能剪切文件", font=font(68, medium=True), fill=TEXT)
draw.line([(86, 392), (250, 392)], fill=ACCENT, width=4)
draw_mixed(draw, (84, 424), "⌘X 选中文件，⌘V 移动过去。", 27, DIM)
draw.text((84, 466), "顺手还带一个找得回来的剪贴板历史。", font=font(27), fill=DIM)

x = 84
for tag in ["全本地 · 不联网", "免费开源", "macOS 13+"]:
    f = font(20)
    width = draw.textlength(tag, font=f)
    draw.rounded_rectangle([x, 536, x + width + 36, 580], radius=22, fill=(33, 37, 49))
    draw.text((x + 18, 546), tag, font=f, fill=(198, 203, 214))
    x += width + 52

os.makedirs(os.path.dirname(OUT), exist_ok=True)
img.save(OUT, "PNG", optimize=True)
print(f"已生成 {OUT} ({W}×{H}, {os.path.getsize(OUT) // 1024} KB)")
