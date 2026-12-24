<p align="center">
  <img src="docs/icon.png" width="128" alt="Quork 图标">
</p>

<h1 align="center">Quork</h1>

<p align="center">
  在访达里 <kbd>⌘X</kbd> 剪切、<kbd>⌘V</kbd> 移动文件；<kbd>⌘⇧V</kbd> 找回复制过的一切。<br>
  住在菜单栏里，数据只留在你的电脑上。
</p>

<p align="center">
  <a href="https://github.com/W-Abel-jia/Quork/releases/latest"><b>下载最新版本</b></a> ·
  <a href="https://w-abel-jia.github.io/Quork/">官网</a> ·
  <a href="https://w-abel-jia.github.io/Quork/privacy.html">隐私政策</a>
</p>

<p align="center">
  <a href="https://github.com/W-Abel-jia/Quork/releases/latest"><img src="https://img.shields.io/github/v/release/W-Abel-jia/Quork?style=flat-square" alt="Release"></a>
  <img src="https://img.shields.io/badge/macOS-13.0+-blue?style=flat-square" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Swift-5.9-orange?style=flat-square" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/自动更新-Sparkle-brightgreen?style=flat-square" alt="Sparkle">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-green?style=flat-square" alt="MIT License"></a>
</p>

---

## ✨ 功能

### ✂️ 访达剪切粘贴（最大差异点）
- 在访达文件列表里按 `⌘X` 标记剪切、到目标文件夹按 `⌘V` 移动——**真正的剪切文件**，不是复制再删
- 移动由访达经 Apple Events 代为执行，所以进度条、`⌘Z` 撤销、跨卷与网络盘行为都和系统原生一致
- 只在焦点是文件列表时接管；重命名输入框里的 `⌘X` 保持原生的剪切文本
- 同名文件自动改名而不覆盖；移动失败保留剪切状态，不会"文件没过去、记录也丢了"

### 📋 剪贴板历史
- 自动记录复制的**文本 / 链接 / 代码 / 图片 / 文件**，按类型筛选、关键词搜索
- 图片缩略图、来源 App 图标一目了然；选中按 `空格` 全尺寸预览（QuickLook 风格）
- 收藏常用内容，独立「★ 收藏」筛选
- 默认只存纯文本，粘贴永不携带格式；需要格式时可在设置里开启「保留富文本（字体、颜色）」
- 容量与自动清理策略可配（最大记录数、超过 N 天清理、收藏永不误删）

### ⚡️ 快捷回复
- 常用话术存成模板，与历史共用一个面板（Tab 切换），双击或回车直接粘贴到当前输入框

### 🔒 隐私与安全
- **一切数据只存本地**：`~/Library/Application Support/MyClip/`，无任何网络上传
- 首次启动明确征求同意后才开启记录
- 密码管理器（1Password / Bitwarden / Enpass / 钥匙串）和系统标记为机密的内容**自动跳过**，不写入历史

### 🔒 隐私与安全
- **一切数据只存本地**：`~/Library/Application Support/MyClip/`，无任何网络上传
- 首次启动明确征求同意后才开启记录
- 密码管理器（1Password / Bitwarden / Enpass / 钥匙串）和系统标记为机密的内容**自动跳过**，不写入历史
- 数据库打不开时自动降级为临时模式并明确告知，绝不闪退

### 🍰 体验细节
- 菜单栏常驻（无 Dock 图标），面板跟随鼠标所在屏幕弹出
- 全程键盘流：搜索、移动、分页、预览、粘贴无需碰鼠标
- 复制/剪切成功有轻提示音（可关、可换音色）
- 崩溃防护、降级运行、自动更新（Sparkle）开箱即用

## ⌨️ 快捷键

| 快捷键 | 作用 |
| --- | --- |
| `⌘⇧V` | 呼出 / 隐藏主面板（历史 Tab） |
| `⌘⇧R` | 呼出主面板并切到快捷回复 Tab |
| `↑` `↓` | 移动选中（到底再按 `↓` 自动翻页） |
| `←` `→` | 上一页 / 下一页 |
| `⏎` | 复制选中条目（快捷回复 Tab 下为粘贴模板） |
| `⌘1` – `⌘9` | 快速选中对应序号条目 |
| `空格` | 打开 / 关闭预览 |
| `Esc` | 关闭预览 → 关闭面板（分层） |
| 双击条目 | 复制并**自动粘贴**到之前的 App |
| Finder 中 `⌘X` / `⌘V` | 剪切 / 移动文件 |

两个全局热键都可以在「设置 → 快捷键」里自定义。

## 📦 安装

1. 从 [Releases](https://github.com/W-Abel-jia/Quork/releases/latest) 下载 `Quork-x.y.z.dmg`
2. 拖入「应用程序」文件夹
3. 首次打开如遇"无法验证开发者"：**右键 App → 打开**（当前为 ad-hoc 签名，Developer ID 公证在路线图上）
4. 按提示授予**辅助功能权限**（全局热键和自动粘贴需要）

> 已开启 Sparkle 自动更新：每天后台检查一次，也可在菜单栏「检查更新…」手动触发。

## 🛠 从源码构建

```bash
# 依赖：Xcode 26+、xcodegen
git clone https://github.com/W-Abel-jia/Quork.git
cd Quork
./build.sh          # 生成工程 + 拉取依赖 + Debug 构建
```

```bash
# 跑单元测试
xcodebuild -project MyClip.xcodeproj -scheme Quork -only-testing:QuorkTests test -destination 'platform=macOS'

# 发布打包（Release + DMG → dist/）
scripts/build_dmg.sh

# 官网素材（截图需要终端具备「屏幕录制」权限）
scripts/capture_screenshots.sh   # 用隔离的示例数据抓面板截图，不碰真实历史
python3 scripts/make_og_image.py # 生成社交分享图
```

> 目录说明：仓库名叫 Quork，但源码目录和工程文件仍沿用旧名 `MyClip*`；`MyClip.xcodeproj` 由 `project.yml` 经 XcodeGen 生成，**请勿手工编辑**。

## 🏗 技术架构

SwiftUI + AppKit，MVVM + 依赖注入，几个值得说的设计：

- **剪贴板监控**：`DistributedNotification` 即时通知 + `changeCount` 有界重试（50/150/300ms），处理管道整体跑在串行后台队列——主线程零磁盘/数据库 I/O，连续复制大图不卡 UI
- **Finder 剪切**：`CGEventTap` 挂在专用后台线程的 runloop，⌘X/⌘V 吞放同步决策、文件移动异步执行，tap 超时自动退避恢复
- **存储**：GRDB（WAL 模式），图片落盘数据库只存引用，hash 窗口去重
- **性能**：缩略图/图标 NSCache 三级缓存，列表异步加载，搜索防抖 + 请求代际防旧结果覆盖
- **更新**：Sparkle 2（EdDSA 签名校验），appcast 托管在本仓库

## 🗺 路线图

- [x] 剪贴板历史 / 搜索 / 筛选 / 收藏
- [x] 快捷回复模板（并入主面板）
- [x] Finder 剪切移动文件
- [x] 预览面板、来源 App 图标、富文本可选保留
- [x] 崩溃防护（数据库降级）、Sparkle 自动更新
- [ ] 多选批量操作（批量删除/收藏/导出）、合并连续复制
- [ ] 历史导出 / 导入（JSON 备份）
- [ ] Developer ID 签名 + 公证（消灭"无法验证开发者"和更新后重授权）
- [ ] 统计页（今日复制数、常用来源）

## 📄 开源许可

本项目基于 [MIT License](LICENSE) 开源，可自由使用、修改和分发，但需保留原始许可声明。

## ❓ FAQ

**更新后热键失效了？**
当前版本为 ad-hoc 签名，macOS 会把更新当作"另一个 App"，辅助功能权限需要重新勾选一次（系统设置 → 隐私与安全性 → 辅助功能）。Developer ID 签名后此问题消失。

**密码会被记录吗？**
不会。密码管理器和系统机密标记的内容会被直接跳过；首次启动也会先征得你的同意。

**数据存在哪 / 怎么彻底清除？**
`~/Library/Application Support/MyClip/`。删除该目录并退出 App 即彻底清空。

---

<p align="center">
  用 <a href="https://github.com/groue/GRDB.swift">GRDB</a> · <a href="https://github.com/sindresorhus/KeyboardShortcuts">KeyboardShortcuts</a> · <a href="https://github.com/sparkle-project/Sparkle">Sparkle</a> 构建
</p>
