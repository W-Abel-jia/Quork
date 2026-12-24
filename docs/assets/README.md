# 站点素材

`index.html` 会引用产品截图；缺失时页面会自动显示「截图即将补充」占位，不会破版。
访达剪切在首页使用原生 HTML 操作示意，不依赖 GIF。

| 文件 | 内容 | 建议尺寸 |
|---|---|---|
| `panel.png` | 剪贴板历史面板（有图片缩略图和来源 App 图标那种） | 窗口原图 |
| `snippets.png` | 快捷回复 Tab | 窗口原图 |
| `preview.png` | 预览面板（空格打开的那层） | 窗口原图 |
| `settings.png` | 设置窗口 | 窗口原图 |
| `og.png` | 社交分享图，由 `scripts/make_og_image.py` 生成 | 1200×630 |

## 怎么产出

**静态截图**：`scripts/capture_screenshots.sh` 会用一份隔离的示例数据（不碰你真实的剪贴板历史）
把面板摆到屏幕中央依次抓图。**它需要终端具备「屏幕录制」权限**，否则 `screencapture`
会报 could not create image from display——去「系统设置 → 隐私与安全性 → 屏幕录制」
勾上你的终端再跑。

手动兜底同样快：按 <kbd>⌘⇧4</kbd> 再按 <kbd>空格</kbd>，点一下窗口即可抓到带阴影的窗口图，
然后按上表命名放进这个目录。

**推广用访达剪切 GIF（可选）**：见 `docs/promo/finder-cut-gif-分镜.md`，按分镜用 Kap 或 QuickTime 录，
再用 `ffmpeg` 压一下：

```bash
ffmpeg -i 录屏.mov -vf "fps=15,scale=1000:-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse" docs/assets/finder-cut.gif
```
