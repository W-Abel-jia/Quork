import Foundation
import Combine
import AppKit

/// 主面板的分页 Tab
enum PanelTab: Hashable {
    case history
    case snippets
    case stats
}

struct KeyboardScrollRequest: Equatable {
    let targetID: String
    let toTop: Bool
    let sequence: Int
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
    /// 仅键盘翻页/导航触发滚动；鼠标点击行不再触发程序滚动居中
    @Published private(set) var scrollRequest: KeyboardScrollRequest?
    private var scrollSequence = 0
    private var scrollTopAfterLoad = false

    // 预览面板（QuickLook 风格，空格切换）
    @Published var previewItem: ClipboardItem? = nil
    var isPreviewing: Bool { previewItem != nil }

    // 分页
    @Published var currentPage = 0
    @Published private(set) var totalCount = 0

    // 删除撤销
    @Published var showUndoToast = false
    // 以下属性在 +Actions / +MultiSelect 扩展中读写，需保持 internal（跨文件扩展不可见 private）
    var lastDeletedItems: [ClipboardItem] = []
    var undoTimer: Timer?
    let pageSize = 10

    // 轻提示横幅（导出成功、批量操作等）
    @Published var noticeMessage: String?
    private var noticeTimer: Timer?

    // 多选批量操作
    @Published var isSelectionMode = false
    @Published var selectedIDs: Set<String> = []
    var lastClickedIndex: Int?

    // 实时连续复制合并状态（由 ClipboardMonitor 广播同步）
    @Published var mergeSnapshot = MergeCopySnapshot()
    var onToggleMergeMode: (() -> Void)?
    var onResetMergeBuffer: (() -> Void)?
    var onExportSelected: ((Set<String>) -> Void)?

    /// 数据库降级模式（磁盘库打不开退到内存库）：UI 显示常驻横幅
    let isStoreDegraded: Bool

    /// 呼出面板时是否处于安全输入模式（密码框/API Key 输入框）：
    /// 此时自动粘贴被系统禁止，面板需提示用户手动 ⌘V
    @Published var isSecureInputActive = false

    let store: ClipboardStore
    let pasteboardWriter: PasteboardWriter
    private var cancellables = Set<AnyCancellable>()

    /// 请求代际：reload/applyFilter 每次 +1，旧请求的异步结果落地前发现
    /// 代际已过期就直接丢弃，防止慢的旧搜索结果覆盖新的列表状态。
    private var requestGeneration = 0

    /// 上次加载完成时的 store.dataVersion。showPanel 据此跳过"数据没变"的
    /// 整轮 reload；totalCount 也只在 version 变化时才重新 COUNT
    private var dataVersionAtLastLoad = -1
    private var loadedQuery: ClipboardItemQuery?
    private var loadedPage: Int?

    /// showPanel 程序化重置时的抑制计数：>0 时筛选 sink 不触发 applyFilter，
    /// 避免"重置搜索词/收藏筛选"引发级联 reload（一次呼出最多 3 次全量查询）
    private var filterSuspendCount = 0

    /// 监听新记录通知，触发刷新
    var onItemCopied: (() -> Void)?
    var onPasteRequested: (() -> Void)?

    init(store: ClipboardStore, monitor: ClipboardMonitor? = nil) {
        self.store = store
        self.pasteboardWriter = PasteboardWriter(store: store, monitor: monitor)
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

    /// showPanel 调用：数据、查询条件和页码都没变时跳过整轮 reload。
    func loadIfDataChanged() {
        let query = currentQuery
        let unchanged = store.dataVersion == dataVersionAtLastLoad
        if unchanged && loadedQuery == query && loadedPage == currentPage && !items.isEmpty {
            return
        }
        loadAll()
    }

    // MARK: - 分页计算

    var totalPages: Int { max(1, (totalCount + pageSize - 1) / pageSize) }

    private var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || selectedType != nil
            || showFavoritesOnly
    }

    private var currentQuery: ClipboardItemQuery {
        ClipboardItemQuery(
            keyword: searchText,
            type: selectedType,
            favoriteOnly: showFavoritesOnly
        )
    }

    var canPrev: Bool { currentPage > 0 }
    var canNext: Bool { (currentPage + 1) * pageSize < totalCount }

    func nextPage() {
        if canNext { currentPage += 1; scrollTopAfterLoad = true; reload() }
    }
    func prevPage() {
        if canPrev { currentPage -= 1; scrollTopAfterLoad = true; reload() }
    }

    // MARK: - 键盘导航

    func selectNext(extendingSelection: Bool = false) {
        guard !items.isEmpty else { return }
        if let idx = selectedIndex {
            if idx + 1 < items.count {
                if selectedIndex != idx + 1 { selectedIndex = idx + 1 }
            } else if canNext {
                nextPage()
                return
            }
        } else {
            selectedIndex = 0
        }
        emitKeyboardScroll(toTop: false)
        if extendingSelection, let idx = selectedIndex, idx < items.count {
            if !isSelectionMode { isSelectionMode = true }
            if !selectedIDs.contains(items[idx].id) { selectedIDs.insert(items[idx].id) }
            lastClickedIndex = idx
        }
        followPreviewToSelection()
    }

    func selectPrev(extendingSelection: Bool = false) {
        guard !items.isEmpty else { return }
        if let idx = selectedIndex, idx > 0 {
            if selectedIndex != idx - 1 { selectedIndex = idx - 1 }
        } else {
            selectedIndex = 0
        }
        emitKeyboardScroll(toTop: false)
        if extendingSelection, let idx = selectedIndex, idx < items.count {
            if !isSelectionMode { isSelectionMode = true }
            if !selectedIDs.contains(items[idx].id) { selectedIDs.insert(items[idx].id) }
            lastClickedIndex = idx
        }
        followPreviewToSelection()
    }

    private func emitKeyboardScroll(toTop: Bool) {
        guard let idx = selectedIndex, idx < items.count else { return }
        scrollSequence &+= 1
        scrollRequest = KeyboardScrollRequest(targetID: items[idx].id, toTop: toTop, sequence: scrollSequence)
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
        if previewItem != nil { previewItem = nil }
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
        performLoad(query: currentQuery, preserveSelection: false)
    }

    private func performLoad(query: ClipboardItemQuery, preserveSelection: Bool) {
        if !isLoading { isLoading = true }
        let page = currentPage
        let offset = currentPage * pageSize
        let size = pageSize
        let previousSelectedID = selectedIndex.flatMap { $0 < items.count ? items[$0].id : nil }
        let previousSelectedIndex = selectedIndex
        let previousPreviewID = previewItem?.id
        let store = self.store   // 在 MainActor 上取出引用，detached 闭包内不再访问隔离属性
        let versionNow = store.dataVersion
        requestGeneration += 1
        let gen = requestGeneration
        // Task.detached：GRDB 查询放后台。普通 Task 会继承 @MainActor，
        // 看似异步实则同步跑主线程，呼出面板/翻页时卡 UI。
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let started = Date()
                let result = try store.loadPage(matching: query, limit: size, offset: offset)
                let elapsed = Date().timeIntervalSince(started)
                if elapsed > 0.05 {
                    // 留一条诊断线索：翻页/呼出慢时先确认查询本身有多慢
                    AppLog.ui.info("历史查询耗时 \(Int(elapsed * 1000))ms (offset \(offset))")
                }
                await MainActor.run {
                    guard self.requestGeneration == gen else { return }
                    self.items = result.items
                    if self.totalCount != result.totalCount { self.totalCount = result.totalCount }
                    self.dataVersionAtLastLoad = versionNow
                    self.loadedQuery = query
                    self.loadedPage = page
                    self.isLoading = false
                    if self.scrollTopAfterLoad {
                        self.scrollTopAfterLoad = false
                        self.selectedIndex = result.items.isEmpty ? nil : 0
                        if let first = result.items.first {
                            self.scrollSequence &+= 1
                            self.scrollRequest = KeyboardScrollRequest(targetID: first.id, toTop: true, sequence: self.scrollSequence)
                        }
                        self.previewItem = nil
                    } else if preserveSelection {
                        if let previousSelectedID,
                           let matchIdx = result.items.firstIndex(where: { $0.id == previousSelectedID }) {
                            self.selectedIndex = matchIdx
                        } else {
                            self.selectedIndex = result.items.isEmpty
                                ? nil
                                : min(previousSelectedIndex ?? 0, result.items.count - 1)
                        }
                        if let pid = previousPreviewID,
                           result.items.contains(where: { $0.id == pid }) {
                            // 保留原 previewItem 实例，避免丢掉已补查的 rtfData
                        } else if self.previewItem != nil {
                            self.previewItem = nil
                        }
                    } else {
                        let target: Int? = result.items.isEmpty ? nil : 0
                        if self.selectedIndex != target { self.selectedIndex = target }
                        self.previewItem = nil
                    }
                    self.lastClickedIndex = nil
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
            .dropFirst()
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
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] type in
                guard let self else { return }
                guard self.filterSuspendCount == 0 else { return }
                self.applyFilter(keyword: self.searchText, type: type,
                                 favoritesOnly: self.showFavoritesOnly)
            }
            .store(in: &cancellables)

        $showFavoritesOnly
            .dropFirst()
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
                let version = self.store.dataVersion
                if self.isFiltering {
                    self.reload()
                    return
                }
                // 通知携带 insert 返回的最新总条数（满库淘汰后 count 不变）；
                // 缺省兜底 +1
                if let count = notification.userInfo?["count"] as? Int {
                    self.totalCount = count
                } else {
                    self.totalCount += 1
                }
                guard self.currentPage == 0 else {
                    self.dataVersionAtLastLoad = -1
                    return
                }
                self.dataVersionAtLastLoad = version
                self.loadedQuery = self.currentQuery
                self.loadedPage = 0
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

        NotificationCenter.default
            .publisher(for: .clipboardItemUpdated)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self, let updated = notification.userInfo?["item"] as? ClipboardItem else { return }
                if !self.isFiltering, let idx = self.items.firstIndex(where: { $0.id == updated.id }) {
                    // 原地替换被合并更新的行：不查库、不重置选中、不关闭预览
                    if self.items[idx] != updated { self.items[idx] = updated }
                    if self.previewItem?.id == updated.id { self.previewItem = updated }
                } else {
                    self.performLoad(query: self.currentQuery, preserveSelection: true)
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: .clipboardMergeStateChanged)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let snapshot = notification.userInfo?["snapshot"] as? MergeCopySnapshot else { return }
                self?.mergeSnapshot = snapshot
            }
            .store(in: &cancellables)
    }

    private func applyFilter(keyword: String, type: ClipboardItemType?, favoritesOnly: Bool) {
        currentPage = 0
        exitSelectionMode()
        performLoad(query: ClipboardItemQuery(
            keyword: keyword,
            type: type,
            favoriteOnly: favoritesOnly
        ), preserveSelection: false)
    }

    // MARK: - 轻提示

    func showNotice(_ message: String, duration: TimeInterval = 3) {
        noticeTimer?.invalidate()
        noticeMessage = message
        noticeTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.noticeMessage = nil
            }
        }
    }

    /// 供 +Actions 扩展调用：收藏变化后按当前筛选条件刷新
    func reloadForFavoriteChange() {
        if isFiltering {
            applyFilter(keyword: searchText, type: selectedType, favoritesOnly: showFavoritesOnly)
        } else {
            performLoad(query: currentQuery, preserveSelection: true)
        }
    }

    /// 供 +Actions 扩展调用：删除完成后更新列表与撤销状态
    func applyDeletionResult(removed: [ClipboardItem], ids: Set<String>) {
        lastDeletedItems = removed
        dataVersionAtLastLoad = -1
        let removedOnPage = items.filter { ids.contains($0.id) }.count
        if !isFiltering && removedOnPage == removed.count {
            items.removeAll { ids.contains($0.id) }
            totalCount = max(0, totalCount - removed.count)
            if currentPage > 0, items.isEmpty, canPrev {
                prevPage()
            } else {
                if previewItem.map({ ids.contains($0.id) }) ?? false { previewItem = nil }
                selectedIndex = items.isEmpty ? nil : min(selectedIndex ?? 0, items.count - 1)
                lastClickedIndex = nil
            }
        } else {
            loadAll()
        }
        showUndoToast = true
    }
}
