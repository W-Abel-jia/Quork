import Foundation
import Combine
import AppKit

/// 主面板的分页 Tab
enum PanelTab: Hashable {
    case history
    case snippets
}

/// 历史列表 ViewModel
@MainActor
final class HistoryViewModel: ObservableObject {

    /// 当前激活的 Tab（历史 / 快捷回复）
    @Published var activeTab: PanelTab = .history

    @Published private(set) var items: [ClipboardItem] = []
    @Published var searchText: String = ""
    @Published var selectedType: ClipboardItemType? = nil
    @Published var showFavoritesOnly = false
    /// 普通 var 而非 @Published：没有任何视图读取它，旧声明每次 reload
    /// 白触发两轮 MainWindow 全面板重算
    var isLoading = false

    // 键盘选中
    @Published var selectedIndex: Int? = nil

    // 预览面板（QuickLook 风格，空格切换）
    @Published var previewItem: ClipboardItem? = nil
    var isPreviewing: Bool { previewItem != nil }

    // 分页
    @Published var currentPage = 0
    @Published private(set) var totalCount = 0

    // 删除撤销
    @Published var showUndoToast = false
    private var lastDeletedItem: ClipboardItem?
    private var undoTimer: Timer?
    let pageSize = 10

    /// 数据库降级模式（磁盘库打不开退到内存库）：UI 显示常驻横幅
    let isStoreDegraded: Bool

    /// 呼出面板时是否处于安全输入模式（密码框/API Key 输入框）：
    /// 此时自动粘贴被系统禁止，面板需提示用户手动 ⌘V
    @Published var isSecureInputActive = false

    private let store: ClipboardStore
    private weak var monitor: ClipboardMonitor?
    private var cancellables = Set<AnyCancellable>()

    /// 请求代际：reload/applyFilter 每次 +1，旧请求的异步结果落地前发现
    /// 代际已过期就直接丢弃，防止慢的旧搜索结果覆盖新的列表状态。
    private var requestGeneration = 0

    /// 上次加载完成时的 store.dataVersion。showPanel 据此跳过"数据没变"的
    /// 整轮 reload；totalCount 也只在 version 变化时才重新 COUNT
    private var dataVersionAtLastLoad = -1

    /// showPanel 程序化重置时的抑制计数：>0 时筛选 sink 不触发 applyFilter，
    /// 避免"重置搜索词/收藏筛选"引发级联 reload（一次呼出最多 3 次全量查询）
    private var filterSuspendCount = 0

    /// 监听新记录通知，触发刷新
    var onItemCopied: (() -> Void)?
    var onPasteRequested: (() -> Void)?

    init(store: ClipboardStore, monitor: ClipboardMonitor? = nil) {
        self.store = store
        self.monitor = monitor
        self.isStoreDegraded = store.isDegraded
        setupSearchBinding()
        setupInsertObserver()
    }

    /// 程序化重置（showPanel 用）：期间 @Published 赋值不触发筛选 sink
    func performSilentReset(_ body: () -> Void) {
        filterSuspendCount += 1
        body()
        filterSuspendCount -= 1
    }

    /// showPanel 调用：数据自上次加载以来没变且非筛选态 → 跳过整轮 reload
    /// （呼出从"2 条 SQL + 全列表重建"变成零成本）
    func loadIfDataChanged() {
        let unchanged = store.dataVersion == dataVersionAtLastLoad
        if unchanged && !isFiltering && !items.isEmpty {
            return
        }
        loadAll()
    }

    // MARK: - 分页计算

    var totalPages: Int { max(1, (totalCount + pageSize - 1) / pageSize) }

    /// 是否处于搜索/筛选/收藏模式（这些模式结果一次取回、不分页）
    private var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || selectedType != nil
            || showFavoritesOnly
    }

    // 筛选模式下禁止翻页：totalCount 是未筛选总数，翻页会跳出筛选上下文
    var canPrev: Bool { !isFiltering && currentPage > 0 }
    var canNext: Bool { !isFiltering && (currentPage + 1) * pageSize < totalCount }

    func nextPage() { if canNext { currentPage += 1; reload() } }
    func prevPage() { if canPrev { currentPage -= 1; reload() } }

    // MARK: - 键盘导航

    func selectNext() {
        guard !items.isEmpty else { return }
        if let idx = selectedIndex {
            if idx + 1 < items.count {
                selectedIndex = idx + 1
            } else if canNext {
                // 已到最后一条且还有下一页：↓ 翻到下一页（reload 会把选中重置到第 0 条）。
                // canNext 已内置"筛选模式禁止翻页"的守卫。
                nextPage()
            }
        } else {
            selectedIndex = 0
        }
        followPreviewToSelection()
    }

    func selectPrev() {
        guard !items.isEmpty else { return }
        if let idx = selectedIndex, idx > 0 {
            selectedIndex = idx - 1
        } else {
            selectedIndex = 0
        }
        followPreviewToSelection()
    }

    // MARK: - 预览

    /// 空格切换预览；预览打开时 ↑↓ 移动选中会联动更新预览内容（QuickLook 行为）
    func togglePreview() {
        if previewItem != nil {
            previewItem = nil
        } else if let idx = selectedIndex, idx < items.count {
            previewItem = items[idx]
            enrichPreviewWithRichText(items[idx])
        }
    }

    /// 预览富文本按需补查：列表查询裁掉了 rtf_data 列，预览要渲染格式时按 id 补取
    private func enrichPreviewWithRichText(_ item: ClipboardItem) {
        guard UserDefaults.standard.bool(forKey: "preserveRichText"),
              item.rtfData == nil,
              item.type == .text || item.type == .link || item.type == .code
        else { return }
        let store = self.store
        let id = item.id
        Task.detached(priority: .utility) { [weak self] in
            guard let full = try? store.loadFullItem(id: id), let rtf = full.rtfData else { return }
            await MainActor.run {
                guard self?.previewItem?.id == id else { return }
                self?.previewItem?.rtfData = rtf
            }
        }
    }

    func closePreview() {
        previewItem = nil
    }

    private func followPreviewToSelection() {
        guard previewItem != nil,
              let idx = selectedIndex, idx < items.count else { return }
        previewItem = items[idx]
        enrichPreviewWithRichText(items[idx])
    }

    func pasteSelected() {
        guard let idx = selectedIndex, idx < items.count else { return }
        copyAndPaste(items[idx])
    }

    func copySelected() {
        guard let idx = selectedIndex, idx < items.count else { return }
        copyToClipboard(items[idx])
    }

    // MARK: - 加载

    /// 重新加载（保持当前搜索/筛选条件），用于面板呼出时
    func loadAll() {
        currentPage = 0
        applyFilter(keyword: searchText, type: selectedType, favoritesOnly: showFavoritesOnly)
    }

    func reload() {
        isLoading = true
        let offset = currentPage * pageSize
        let size = pageSize
        let store = self.store   // 在 MainActor 上取出引用，detached 闭包内不再访问隔离属性
        let versionNow = store.dataVersion
        // totalCount 缓存：数据没变就不重复 COUNT(*)
        let cachedCount = (versionNow == dataVersionAtLastLoad) ? totalCount : nil
        requestGeneration += 1
        let gen = requestGeneration
        // Task.detached：GRDB 查询放后台。普通 Task 会继承 @MainActor，
        // 看似异步实则同步跑主线程，呼出面板/翻页时卡 UI。
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let started = Date()
                let items = try store.loadItems(limit: size, offset: offset)
                let count = cachedCount ?? ((try? store.count()) ?? 0)
                let elapsed = Date().timeIntervalSince(started)
                if elapsed > 0.05 {
                    // 留一条诊断线索：翻页/呼出慢时先确认查询本身有多慢
                    AppLog.ui.info("历史查询耗时 \(Int(elapsed * 1000))ms (offset \(offset))")
                }
                await MainActor.run {
                    guard self.requestGeneration == gen else { return }
                    self.items = items
                    self.totalCount = count
                    self.dataVersionAtLastLoad = versionNow
                    self.isLoading = false
                    self.selectedIndex = items.isEmpty ? nil : 0
                    self.previewItem = nil
                }
            } catch {
                AppLog.ui.error("加载失败: \(error.localizedDescription)")
                await MainActor.run {
                    guard self.requestGeneration == gen else { return }
                    self.isLoading = false
                }
            }
        }
    }

    // MARK: - 搜索绑定（防抖）

    private func setupSearchBinding() {
        // 注意：@Published 的 $ 发布者是 willSet 语义——sink 执行时属性存储尚未更新，
        // 闭包里再读 self.selectedType / self.showFavoritesOnly 会拿到旧值（筛选慢一拍的 bug）。
        // 因此 sink 必须使用发布出来的新值显式传参。
        $searchText
            .removeDuplicates()
            .debounce(for: .seconds(AppConstants.searchDebounce), scheduler: RunLoop.main)
            .sink { [weak self] keyword in
                guard let self else { return }
                guard self.filterSuspendCount == 0 else { return }
                self.applyFilter(keyword: keyword, type: self.selectedType,
                                 favoritesOnly: self.showFavoritesOnly)
            }
            .store(in: &cancellables)

        $selectedType
            .removeDuplicates()
            .sink { [weak self] type in
                guard let self else { return }
                guard self.filterSuspendCount == 0 else { return }
                self.applyFilter(keyword: self.searchText, type: type,
                                 favoritesOnly: self.showFavoritesOnly)
            }
            .store(in: &cancellables)

        $showFavoritesOnly
            .removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                guard self.filterSuspendCount == 0 else { return }
                self.applyFilter(keyword: self.searchText, type: self.selectedType,
                                 favoritesOnly: on)
            }
            .store(in: &cancellables)
    }

    /// 监控写入新记录后通知这里：第 0 页且非筛选态时头部插入一行，
    /// 不用整轮 reload（也修掉了"面板开着时新记录不可见"的旧问题）
    private func setupInsertObserver() {
        NotificationCenter.default
            .publisher(for: .clipboardItemInserted)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self,
                      let item = notification.userInfo?["item"] as? ClipboardItem else { return }
                self.dataVersionAtLastLoad = self.store.dataVersion
                // 通知携带 insert 返回的最新总条数（满库淘汰后 count 不变）；
                // 缺省兜底 +1
                if let count = notification.userInfo?["count"] as? Int {
                    self.totalCount = count
                } else {
                    self.totalCount += 1
                }
                guard !self.isFiltering, self.currentPage == 0 else { return }
                self.items.insert(item, at: 0)
                if self.items.count > self.pageSize {
                    self.items.removeLast()
                }
                // 选中位置整体后移一位，保持指向同一条目
                if let idx = self.selectedIndex {
                    self.selectedIndex = min(idx + 1, self.items.count - 1)
                }
            }
            .store(in: &cancellables)
    }

    private func applyFilter(keyword: String, type: ClipboardItemType?, favoritesOnly: Bool) {
        // 搜索/筛选/收藏模式不分页，重置为第 0 页取全部结果
        currentPage = 0
        let size = pageSize
        let store = self.store
        requestGeneration += 1
        let gen = requestGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result: [ClipboardItem]
                let trimmed = keyword.trimmingCharacters(in: .whitespaces)

                if favoritesOnly {
                    // 收藏与类型筛选互斥（chip 交互上排他），只与搜索词叠加
                    result = trimmed.isEmpty
                        ? try store.loadFavorites()
                        : try store.search(keyword: trimmed, favoriteOnly: true)
                } else if trimmed.isEmpty && type == nil {
                    result = try store.loadItems(limit: size, offset: 0)
                } else if !trimmed.isEmpty {
                    result = try store.search(keyword: trimmed, type: type)
                } else if let type {
                    result = try store.loadByType(type)
                } else {
                    result = try store.loadItems(limit: size, offset: 0)
                }

                let count = (try? store.count()) ?? 0
                await MainActor.run {
                    guard self.requestGeneration == gen else { return }
                    self.items = result
                    self.totalCount = count
                    self.previewItem = nil
                }
            } catch {
                AppLog.ui.error("筛选失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - 操作

    /// 仅复制到剪贴板（右键菜单用）
    func copyToClipboard(_ item: ClipboardItem) {
        writeToPasteboard(item)
        AppLog.ui.info("已复制到剪贴板: \(item.type.rawValue)")
        onItemCopied?()
    }

    /// 复制并自动粘贴到目标 App（双击用）
    func copyAndPaste(_ item: ClipboardItem) {
        writeToPasteboard(item)
        AppLog.ui.info("已复制并准备粘贴: \(item.type.rawValue)")
        onPasteRequested?()
    }

    private func writeToPasteboard(_ item: ClipboardItem) {
        let pb = NSPasteboard.general

        switch item.type {
        case .text, .link, .code:
            // "去除首尾空白"是用户可选的额外清理
            var text = item.content
            if UserDefaults.standard.bool(forKey: "trimWhitespaceOnCopy") {
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            pb.clearContents()
            pb.setString(text, forType: .string)
            // "保留富文本格式"开启且记录含 RTF 时，追加 RTF 表示：
            // 同一 pasteboard item 携带 纯文本+RTF 两种表示，
            // 目标 App 支持富文本则还原格式，只收纯文本则自动降级。
            // 列表查询裁掉了 rtf_data 列，这里按需补查（低频路径，pool 读约亚毫秒级）
            if UserDefaults.standard.bool(forKey: "preserveRichText") {
                var rtf = item.rtfData
                if rtf == nil {
                    rtf = try? store.loadFullItem(id: item.id)?.rtfData
                }
                if let rtf {
                    pb.setData(rtf, forType: .rtf)
                }
            }
        case .image:
            // 优先用 ThumbnailCache 里已解码的全尺寸图（列表行加载时已缓存），
            // 未命中才同步解码——避免复制大图片时主线程读盘解码卡 UI。
            // 且必须在 payload 就绪后才 clearContents，否则图片缺失会白清空用户剪贴板。
            guard let path = item.dataPath else { return }
            let image = ThumbnailCache.shared.cachedImage(forPath: path)
                ?? NSImage(contentsOfFile: path)
            guard let image, let tiff = image.tiffRepresentation else {
                AppLog.ui.warning("图片文件已缺失，取消复制（保留当前剪贴板）: \(item.preview)")
                return
            }
            ThumbnailCache.shared.storeImage(image, forPath: path)
            pb.clearContents()
            pb.setData(tiff, forType: .tiff)
        case .file:
            let url = URL(fileURLWithPath: item.content)
            guard FileManager.default.fileExists(atPath: url.path) else {
                AppLog.ui.warning("文件已不存在，取消复制（保留当前剪贴板）: \(item.preview)")
                return
            }
            pb.clearContents()
            pb.writeObjects([url as NSURL])
        }

        // 写入完成后把监控的 lastChangeCount 对齐到当前 changeCount，
        // 避免被自身写入误记为历史（替代旧的 suppressCount 计数抑制）。
        monitor?.absorbChangeCount()
    }

    /// 切换收藏
    func toggleFavorite(_ item: ClipboardItem) {
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try store.toggleFavorite(id: item.id)
                await MainActor.run {
                    // 筛选/搜索/收藏模式下要按当前条件重新过滤——
                    // 收藏模式下取消收藏，该条必须立即从列表消失；
                    // 直接 reload() 会跳出筛选上下文（同时修复搜索态切收藏重置列表的旧问题）
                    if self.isFiltering {
                        self.applyFilter(keyword: self.searchText, type: self.selectedType,
                                         favoritesOnly: self.showFavoritesOnly)
                    } else {
                        self.reload()
                    }
                }
            } catch {
                AppLog.ui.error("收藏切换失败: \(error.localizedDescription)")
            }
        }
    }

    /// 删除单条（5s 内可撤销）
    func delete(_ item: ClipboardItem) {
        // 取消之前的撤销计时器；上一次删除已失去撤销机会，其图片文件随本次
        // 后台任务一起清理（文件 I/O 不放主线程）。
        undoTimer?.invalidate()
        let previous = lastDeletedItem
        lastDeletedItem = nil
        let store = self.store

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            if let previous {
                store.removeImageFile(for: previous)
            }
            do {
                let deletedItem = try store.delete(id: item.id) ?? item
                await MainActor.run {
                    self.lastDeletedItem = deletedItem
                    self.items.removeAll { $0.id == item.id }
                    self.totalCount = max(0, self.totalCount - 1)
                    if self.previewItem?.id == item.id { self.previewItem = nil }
                    self.selectedIndex = self.items.isEmpty
                        ? nil
                        : min(self.selectedIndex ?? 0, self.items.count - 1)
                    self.showUndoToast = true
                    // 5s 后自动清除撤销状态，并释放图片文件
                    self.undoTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                        Task { @MainActor in
                            guard let self else { return }
                            self.showUndoToast = false
                            let deleted = self.lastDeletedItem
                            self.lastDeletedItem = nil
                            if let deleted {
                                Task.detached { store.removeImageFile(for: deleted) }
                            }
                        }
                    }
                }
            } catch {
                AppLog.ui.error("删除失败: \(error.localizedDescription)")
            }
        }
    }

    /// 撤销最近一次删除
    func undoDelete() {
        guard let item = lastDeletedItem else { return }
        undoTimer?.invalidate()
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try store.insert(item)
                await MainActor.run {
                    self.lastDeletedItem = nil
                    self.showUndoToast = false
                    self.totalCount += 1
                    self.reload()
                }
            } catch {
                AppLog.ui.error("撤销删除失败: \(error.localizedDescription)")
            }
        }
    }

    /// 清空全部（保留收藏）
    func clearAll() {
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try store.clearAll(keepingFavorites: true)
                await MainActor.run {
                    self.currentPage = 0
                    self.reload()
                }
            } catch {
                AppLog.ui.error("清空失败: \(error.localizedDescription)")
            }
        }
    }
}