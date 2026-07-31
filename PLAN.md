# MyClip 项目规划

> macOS 原生剪贴板管理工具 · SwiftUI · 标准版

## 一、项目定位

参考 OneClip 做一个**自用优先**的 macOS 剪贴板管理工具。不追求功能大而全，先把核心体验做扎实：**复制即记、呼出即搜、选中即贴**。

### 与 OneClip 的差异（我们改进的地方）

| 维度 | OneClip 早期开源版 | MyClip |
|------|-------------------|--------|
| 存储 | 文件系统 + items.json（按日期分文件夹） | **SQLite + WAL**，查询/分页/索引能力更强 |
| 模块化 | 巨型文件（ContentView 168KB、OneClipApp 129KB、ClipboardManager 142KB） | **MVVM 分层**，单文件不超 500 行 |
| 单例 | ClipboardManager.shared 全局单例泛滥 | **依赖注入**，Service 通过环境注入，便于测试 |
| 热键 | Carbon API + NSEvent 备用，KeyCode 硬编码 | 同方案但 **KeyCode 抽枚举**，支持用户自定义绑定 |
| 监控策略 | 固定 Timer + 智能间隔（0.6/2.0/5.0s） | 复用其智能间隔策略，但 **changeCount 轮询 + DistributedNotification 双保险** |
| 搜索 | didSet 全量刷新 | **防抖 + 索引预计算**，避免每字符重算 |

---

## 二、技术选型

### 核心技术

| 技术 | 版本 | 用途 |
|------|------|------|
| Swift | 5.9+ | 主语言 |
| SwiftUI | macOS 13+ | UI 框架（最低 macOS 13，用 NavigationSplitView 等新 API） |
| AppKit | — | NSPasteboard、NSStatusItem、NSWindow（SwiftUI 桥接） |
| Carbon | — | RegisterEventHotKey 全局热键 |
| SQLite3 | 系统自带 | 持久化（C API，无需第三方库） |

### 第三方库（克制引入）

| 库 | 用途 | 引入方式 | 必要性 |
|----|------|---------|--------|
| **GRDB.swift** | SQLite ORM 封装，比裸 C API 安全很多 | SPM | 强烈推荐 |
| **Sparkle** | 自动更新 | SPM | 可选（后期） |
| **KeyboardShortcuts**（Sindre Sorhus） | 现代热键封装，比手写 Carbon 省心 | SPM | 可选替代 |

> 原则：能用系统 API 的不引第三方。GRDB 是唯一强依赖，因为它把 SQLite 的线程安全和类型映射处理得比手写好太多。如果你倾向零依赖，也可以用系统 SQLite3 C API，我配套封装。

### 最低系统版本
**macOS 13.0+**（Ventura）。理由：NavigationSplitView、Layout 协议、Table 增强都在 13 引入；OneClip 要求 12，但我们不需要兼容那么低。

---

## 三、项目结构

```
MyClip/
├���─ MyClip.xcodeproj
├── MyClip/
│   ├── App/
│   │   ├── MyClipApp.swift            # @main 入口，依赖注入容器
│   │   └── AppDelegate.swift          # NSApplication 代理（LSUIElement、状态栏）
│   │
│   ├── Models/
│   │   ├── ClipboardItem.swift        # 数据模型（struct + Codable）
│   │   ├── ClipboardItemType.swift    # 枚举：text/image/file/...
│   │   └── ClipSnippet.swift          # 快捷回复模板模型
│   │
│   ├── Services/
│   │   ├── ClipboardMonitor.swift     # 剪贴板监控（pasteboard.changed + 轮询）
│   │   ├── ClipboardStore.swift       # SQLite 持久化（GRDB）
│   │   ├── HotkeyManager.swift        # 全局热键注册（Carbon）
│   │   ├── PermissionsManager.swift   # 辅助功能权限申请与监测
│   │   ├── SettingsStore.swift        # UserDefaults 偏好封装
│   │   └── WindowManager.swift        # 主窗口/悬浮窗的显示控制
│   │
│   ├── ViewModels/
│   │   ├── HistoryViewModel.swift     # 历史列表：加载/搜索/筛选/分页
│   │   ├── SnippetViewModel.swift     # 快捷回复管理
│   │   └── SettingsViewModel.swift    # 设置页
│   │
│   ├── Views/
│   │   ├── MainWindow.swift           # 主窗口容器
│   │   ├── HistoryListRow.swift       # 单条记录行视图
│   │   ├── HistoryDetailView.swift    # 详情预览
│   │   ├── SearchBar.swift            # 搜索框（防抖）
│   │   ├── FilterSidebar.swift        # 类型筛选侧栏
│   │   ├── SnippetPanel.swift         # 快捷回复面板
│   │   └── SettingsView.swift         # 设置页
│   │
│   ├── Components/
│   │   ├── StatusBarController.swift  # 菜单栏图标
│   │   ├── EmptyStateView.swift       # 空状态
│   │   └── PreviewRenderer.swift      # 图片/文件预览渲染
│   │
│   ├── Support/
│   │   ├── Logger.swift               # 统一日志（os.Logger）
│   │   ├── KeyCodes.swift             # 键码枚举（替代硬编码）
│   │   └── Constants.swift
│   │
│   ├── Resources/
│   │   ├── Assets.xcassets
│   │   └── MyClip.entitlements
│   │
│   └── Preview Content/
│
├── MyClipTests/
└── MyClipUITests/
```

### 模块职责边界

- **Models**：纯数据结构，无副作用，可单元测试
- **Services**：平台能力封装，每个 Service 一个职责，通过协议暴露给 VM
- **ViewModels**：@MainActor，持有 Service 引用，驱动 UI 状态
- **Views**：纯展示，不直接访问 Service，只绑 VM
- **单文件不超过 500 行**——硬性约束，超了就拆

---

## 四、分阶段实现路线

### 阶段 1 · MVP 闭环（目标：能用）

让"复制 → 记录 → 呼出 → 搜索 → 粘贴"这条链路跑通。

| 序号 | 任务 | 关键点 |
|------|------|--------|
| 1.1 | Xcode 工程脚手架 | macOS 13、SwiftUI lifecycle、LSUIElement=true（无 Dock 图标） |
| 1.2 | 数据模型 + SQLite 建表 | GRDB，items 表：id/content/type/timestamp/data_path/is_favorite/preview |
| 1.3 | ClipboardMonitor | DistributedNotification + Timer 轮询 changeCount，去重（hash + 0.5s 窗口） |
| 1.4 | 状态栏图标 + 主窗口 | NSStatusItem，⌘⇧V 呼出主窗口 |
| 1.5 | 历史列表 + 搜索 | List + 防抖搜索（300ms），点击复制到 pasteboard |
| 1.6 | HotkeyManager | Carbon RegisterEventHotKey，⌘⇧V 注册 |
| 1.7 | 权限引导 | 首次启动申请 Accessibility，带跳转系统设置 |

**MVP 验收**：复制文本 → ⌘⇧V 呼出 → 看到记录 → 搜索能搜到 → 点一下能粘贴回去。

### 阶段 2 · 标准版（目标：好用）

在 MVP 上补齐图片/文件、分类筛选、收藏置顶、快捷回复。

| 序号 | 任务 | 关键点 |
|------|------|--------|
| 2.1 | 图片类型支持 | NSPasteboard 读 NSImage，存文件到 AppSupport，DB 存路径 |
| 2.2 | 文件类型支持 | 读 fileURL，存元数据，支持重新写入剪贴板 |
| 2.3 | 类型筛选侧栏 | NavigationSplitView，按 text/image/file 筛选 |
| 2.4 | 收藏与置顶 | is_favorite 字段，置顶排序，收藏页 |
| 2.5 | 删除与撤销 | 滑动删除 + 5s 撤销 toast |
| 2.6 | 快捷回复模板 | Snippet 模型 + 独立面板，支持文本/图片，⌘⇧R 呼出 |
| 2.7 | 详情预览 | 文本高亮、图片缩略、文件信息 |
| 2.8 | 设置页 | 启动项、最大条数、自动清理天数、热键自定义 |

**标准版验收**：日常用 OneClip 的核心场景都能覆盖，可作主力工具。

### 阶段 3 · 进阶（按需，不一定做）

- OCR 文本识别（Vision framework）
- 划词翻译（调系统翻译 API 或本地模型）
- 局域网同步（MultipeerConnectivity 或自建 Bonjour）
- 脚本系统（JavaScriptCore）
- 访达剪切增强（⌘X 剪切文件）

---

## 五、关键技术点备忘

### 1. 剪贴板监控（核心中的核心）

OneClip 用 **DistributedNotificationCenter 监听 `com.apple.pasteboard.changed` + Timer 轮询 `changeCount`** 双保险。原因是：通知有时会丢，尤其在快速连续复制时；轮询兜底但费电。我们沿用，但加智能间隔：

```
活跃状态（用户有输入）  → 0.6s 轮询
不活跃（5 分钟无输入） → 2.0s 轮询
休眠（屏幕睡眠/切后台）→ 5.0s 轮询
```

去重：对内容算 hash，0.5s 窗口内相同 hash 跳过（解决浏览器复制会触发多次通知的问题）。

### 2. 全局热键

Carbon `RegisterEventHotKey` 是 macOS 上唯一可靠的全局热键方案，但需要 **Accessibility 权限**。流程：
1. 启动时检查 `AXIsProcessTrusted()`
2. 没权限则 `AXIsProcessTrustedWithOptions` 弹系统授权框，引导用户去设置
3. 权限拿到后注册 Carbon 热键
4. 监听权限变化（30s 轮询），拿到权限自动切换

**KeyCode 抽枚举**（OneClip 硬编码 9=V 这种很难维护）：
```swift
enum KeyCode: UInt16 {
    case v = 9, c = 8, r = 15, d = 2, x = 7
    // ...
}
```

### 3. SQLite 存储设计

```sql
CREATE TABLE items (
    id          TEXT PRIMARY KEY,       -- UUID
    content     TEXT NOT NULL,          -- 文本内容或文件名
    type        TEXT NOT NULL,          -- text/image/file/...
    timestamp   REAL NOT NULL,          -- Date.timeIntervalSince1970
    data_path   TEXT,                   -- 图片/文件在 AppSupport 的路径
    preview     TEXT,                   -- 预览文本（搜索用，截断）
    is_favorite INTEGER DEFAULT 0,
    hash        TEXT,                   -- 内容哈希，去重用
    app_source  TEXT                    -- 来源 App（可选）
);
CREATE INDEX idx_timestamp ON items(timestamp DESC);
CREATE INDEX idx_type ON items(type);
CREATE INDEX idx_hash ON items(hash);
```

WAL 模式开启：`PRAGMA journal_mode=WAL`，并发读写不阻塞。

### 4. 无 Dock 图标的常驻应用

Info.plist 设 `LSUIElement = YES`，应用不显示在 Dock，只在菜单栏有图标。主窗口用 `NSPanel` 或 SwiftUI 的 `.windowResizability` + 隐藏标题栏，做成浮动面板风格。

### 5. 权限清单

| 权限 | 必需 | 用途 |
|------|------|------|
| Accessibility | ✅ | 全局热键 |
| 完全磁盘访问 | 可选 | 复制某些受保护文件时需要 |

---

## 六、开发节奏建议

- **第一周**：阶段 1 全部，跑通 MVP
- **第二周**：阶段 2.1-2.4（图片文件 + 筛选 + 收藏）
- **第三周**：阶段 2.5-2.8（删除撤销 + 快捷回复 + 设置）
- 之后按需推进阶段 3

每个阶段完成后做一次"自用一周"测试，发现问题再迭代。

---

## 七、待决策项

1. **是否引入 GRDB.swift？** 推荐：是。替代方案是裸 SQLite3 C API，工作量大且易错。
2. **热键库用 KeyboardShortcuts 还是手写 Carbon？** 推荐：先手写（学原理），后期觉得维护烦再换库。
3. **要不要做 iCloud 同步？** 阶段 3 再说，标准版只本地。
4. **UI 风格？** 建议 macOS 原生风格（跟随系统浅色/深色），不自己造设计语言。
