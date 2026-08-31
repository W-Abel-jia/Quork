# 访达剪切演示 GIF · 分镜脚本

这张图是全站最重要的素材——它一秒说明产品价值，所以值得手工录一遍。
自动录制需要「屏幕录制」权限且很难摆出干净的桌面，手动 15 秒就能搞定。

## 准备

1. **桌面清干净**：临时把桌面图标藏起来
   `defaults write com.apple.finder CreateDesktop false && killall Finder`
   （录完恢复：`defaults write com.apple.finder CreateDesktop true && killall Finder`）
2. **准备两个访达窗口位置**：只用一个窗口，中途切换目录，这样更能体现"不用摆两个窗口"
3. **准备示例文件**：在「下载」里放 3 个名字干净的文件，比如
   `设计稿-v2.sketch` / `合同扫描件.pdf` / `会议录音.m4a`
4. **目标目录**：在「文档」下建一个空文件夹 `项目资料`
5. 确认 Quork 正在运行且已授予辅助功能权限（否则 ⌘X 不会被接管）
6. 录制工具：[Kap](https://getkap.co)（推荐，直接导出 GIF）或 QuickTime 录屏后转码

## 分镜（总长 12–15 秒）

| 时间 | 画面 | 操作要点 |
|---|---|---|
| 0–2s | 访达「下载」文件夹，列表视图 | 静止 1 秒让观众看清起点 |
| 2–4s | 鼠标框选 3 个文件 | 选中要明显，别选太快 |
| 4–5s | 按 <kbd>⌘X</kbd> | **停 1 秒**，让观众看到图标变成待移动状态 |
| 5–8s | 侧边栏点「文档」→ 双击进入 `项目资料` | 不要太快，路径变化要看得清 |
| 8–9s | 按 <kbd>⌘V</kbd> | 文件出现在空文件夹里 |
| 9–12s | 静止在结果画面 | 留白让观众消化 |
| 12–15s | （可选）返回「下载」显示文件确实不在了 | 这一段最能证明"是移动不是复制" |

**录制注意**

- 窗口大小控制在 1000×700 左右，别全屏——GIF 会太大且细节看不清
- 深色模式和浅色模式选一个，和站点主色调一致的话深色更好看
- 鼠标移动放慢一点，GIF 掉帧后快速移动会看不出轨迹
- 如果录屏软件能显示按键提示（Kap 没有，Screen Studio 有），把 ⌘X / ⌘V 打在画面上效果更好；没有也没关系，站点文案已经写了

## 转码与压缩

录成 `.mov` 之后转 GIF（帧率和宽度是体积的关键，目标 < 4MB）：

```bash
ffmpeg -i 录屏.mov \
  -vf "fps=15,scale=1000:-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse" \
  docs/assets/finder-cut.gif
```

体积还是太大就依次降：`fps=12` → `scale=880` → 剪掉最后的回看片段。

检查一下最终大小：

```bash
ls -lh docs/assets/finder-cut.gif
```

放进 `docs/assets/finder-cut.gif` 后站点首屏会自动用上（现在显示的是「演示动图即将补充」占位）。

## 备选：录成 MP4 而不是 GIF

如果 GIF 压不到满意的质量，可以改用 `<video>`：体积能小一半、画质更好，但需要改一下 `docs/index.html` 里那个 `<img>` 标签。转码命令：

```bash
ffmpeg -i 录屏.mov -vcodec h264 -crf 26 -pix_fmt yuv420p -an docs/assets/finder-cut.mp4
```

要换成 video 标签的话跟我说，我改。
