import Foundation
import Combine
import AppKit

/// 历史列表 ViewModel
@MainActor
final class HistoryViewModel: ObservableObject {

    @Published private(set) var items: [ClipboardItem] = []
    @Published var searchText: String = ""
    @Published var selectedType: ClipboardItemType? = nil
    @Published private(set) var isLoading = false

    // 键盘选中
    @Published var selectedIndex: Int? = nil

    // 分页
    @Published var currentPage = 0
    @Published private(set) var totalCount = 0

    // 删除撤销
    @Published var showUndoToast = false
    private var lastDeletedItem: ClipboardItem?
    private var undoTimer: Timer?
    let pageSize = 10

    private let store: ClipboardStore
    private weak var monitor: ClipboardMonitor?
    private var cancellables = Set<AnyCancellable>()

    /// 监听新记录通知，触发刷新
    var onItemCopied: (() -> Void)?
    var onPasteRequested: (() -> Void)?

    init(store: ClipboardStore, monitor: ClipboardMonitor? = nil) {
        self.store = store
        self.monitor = monitor
        setupSearchBinding()
    }

    // MARK: - 分页计算

    var totalPages: Int { max(1, (totalCount + pageSize - 1) / pageSize) }
    var canPrev: Bool { currentPage > 0 }
    var canNext: Bool { (currentPage + 1) * pageSize < totalCount }

    func nextPage() { if canNext { currentPage += 1; reload() } }
    func prevPage() { if canPrev { currentPage -= 1; reload() } }

    // MARK: - 键盘导航

    func selectNext() {
        guard !items.isEmpty else { return }
        if let idx = selectedIndex {
            selectedIndex = min(idx + 1, items.count - 1)
        } else {
            selectedIndex = 0
        }
    }

    func selectPrev() {
        guard !items.isEmpty else { return }
        if let idx = selectedIndex, idx > 0 {
            selectedIndex = idx - 1
        } else {
            selectedIndex = 0
        }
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
        applyFilter(keyword: searchText)
    }

    func reload() {
        isLoading = true
        let offset = currentPage * pageSize
        Task {
            do {
                let items = try store.loadItems(limit: pageSize, offset: offset)
                let count = (try? store.count()) ?? 0
                await MainActor.run {
                    self.items = items
                    self.totalCount = count
                    self.isLoading = false
                    self.selectedIndex = items.isEmpty ? nil : 0
                }
            } catch {
                AppLog.ui.error("加载失败: \(error.localizedDescription)")
                await MainActor.run { self.isLoading = false }
            }
        }
    }

    // MARK: - 搜索绑定（防抖）

    private func setupSearchBinding() {
        $searchText
            .removeDuplicates()
            .debounce(for: .seconds(AppConstants.searchDebounce), scheduler: RunLoop.main)
            .sink { [weak self] keyword in
                self?.applyFilter(keyword: keyword)
            }
            .store(in: &cancellables)

        $selectedType
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.applyFilter(keyword: self?.searchText ?? "")
            }
            .store(in: &cancellables)
    }

    private func applyFilter(keyword: String) {
        // 搜索/筛选时不分页，重置为第 0 页取全部结果
        currentPage = 0
        Task {
            do {
                let result: [ClipboardItem]
                let trimmed = keyword.trimmingCharacters(in: .whitespaces)

                if trimmed.isEmpty && selectedType == nil {
                    result = try store.loadItems(limit: pageSize, offset: 0)
                } else if !trimmed.isEmpty {
                    result = try store.search(keyword: trimmed, type: selectedType)
                } else if let type = selectedType {
                    result = try store.loadByType(type)
                } else {
                    result = try store.loadItems(limit: pageSize, offset: 0)
                }

                let count = (try? store.count()) ?? 0
                await MainActor.run {
                    self.items = result
                    self.totalCount = count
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
        // 抑制监控捕获自身写入，避免循环记录
        monitor?.suppressNextCapture()

        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.type {
        case .text, .link, .code:
            pb.setString(item.content, forType: .string)
        case .image:
            if let path = item.dataPath,
               let image = NSImage(contentsOfFile: path),
               let tiff = image.tiffRepresentation {
                pb.setData(tiff, forType: .tiff)
            }
        case .file:
            let url = URL(fileURLWithPath: item.content)
            pb.writeObjects([url as NSURL])
        }
    }

    /// 切换收藏
    func toggleFavorite(_ item: ClipboardItem) {
        Task {
            do {
                try store.toggleFavorite(id: item.id)
                await MainActor.run { self.reload() }
            } catch {
                AppLog.ui.error("收藏切换失败: \(error.localizedDescription)")
            }
        }
    }

    /// 删除单条（5s 内可撤销）
    func delete(_ item: ClipboardItem) {
        // 取消之前的撤销计时器
        undoTimer?.invalidate()

        Task {
            do {
                try store.delete(id: item.id)
                await MainActor.run {
                    self.lastDeletedItem = item
                    self.items.removeAll { $0.id == item.id }
                    self.showUndoToast = true
                    // 5s 后自动清除撤销状态
                    self.undoTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                        Task { @MainActor in
                            self?.showUndoToast = false
                            self?.lastDeletedItem = nil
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
        Task {
            do {
                try store.insert(item)
                await MainActor.run {
                    self.lastDeletedItem = nil
                    self.showUndoToast = false
                    self.reload()
                }
            } catch {
                AppLog.ui.error("撤销删除失败: \(error.localizedDescription)")
            }
        }
    }

    /// 清空全部（保留收藏）
    func clearAll() {
        Task {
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