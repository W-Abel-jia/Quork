import Foundation
import Combine

/// 快捷回复模板 ViewModel
@MainActor
final class SnippetViewModel: ObservableObject {

    @Published private(set) var snippets: [ClipSnippet] = []
    @Published var searchText: String = ""

    // 键盘选中（主面板 Tab 内 ↑↓ 导航）
    @Published var selectedIndex: Int? = nil

    private let store: ClipboardStore
    private var cancellables = Set<AnyCancellable>()

    /// showPanel 程序化重置时的抑制计数：>0 时搜索 sink 不触发 filterSnippets，
    /// 避免重置搜索词引发一次多余的加载
    private var filterSuspendCount = 0
    /// 上次加载完成时的 store.dataVersion，数据没变则跳过加载
    private var dataVersionAtLastLoad = -1

    /// 粘贴回调：传入 snippet.content，由 AppDelegate 执行写入剪贴板 + 自动粘贴
    var onPasteRequested: ((String) -> Void)?

    init(store: ClipboardStore) {
        self.store = store
        $searchText
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .seconds(AppConstants.searchDebounce), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.filterSuspendCount == 0 else { return }
                self.filterSnippets()
            }
            .store(in: &cancellables)
    }

    /// 程序化重置（showPanel 用）：期间 @Published 赋值不触发搜索 sink
    func performSilentReset(_ body: () -> Void) {
        filterSuspendCount += 1
        body()
        filterSuspendCount -= 1
    }

    /// showPanel / onAppear 调用：数据没变且非搜索态 → 跳过加载
    func loadIfDataChanged() {
        let unchanged = store.dataVersion == dataVersionAtLastLoad
        if unchanged && searchText.trimmingCharacters(in: .whitespaces).isEmpty && !snippets.isEmpty {
            return
        }
        loadAll()
    }

    func loadAll() {
        // detached：普通 Task 会继承 @MainActor，GRDB 查询会同步跑主线程
        let store = self.store
        let versionNow = store.dataVersion
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try store.loadSnippets()
                await MainActor.run {
                    self.snippets = result
                    self.selectedIndex = result.isEmpty ? nil : 0
                    self.dataVersionAtLastLoad = versionNow
                }
            } catch {
                AppLog.ui.error("加载模板失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - 键盘导航

    func selectNext() {
        guard !snippets.isEmpty else { return }
        if let idx = selectedIndex {
            selectedIndex = min(idx + 1, snippets.count - 1)
        } else {
            selectedIndex = 0
        }
    }

    func selectPrev() {
        guard !snippets.isEmpty else { return }
        if let idx = selectedIndex, idx > 0 {
            selectedIndex = idx - 1
        } else {
            selectedIndex = 0
        }
    }

    func pasteSelected() {
        guard let idx = selectedIndex, idx < snippets.count else { return }
        paste(snippets[idx])
    }

    private func filterSnippets() {
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            loadAll()
        } else {
            snippets = snippets.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.content.localizedCaseInsensitiveContains(trimmed)
            }
            selectedIndex = snippets.isEmpty ? nil : 0
        }
    }

    func add(title: String, content: String, category: String? = nil) {
        let snippet = ClipSnippet(title: title, content: content, category: category)
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try store.saveSnippet(snippet)
                await MainActor.run { self.loadAll() }
            } catch {
                AppLog.ui.error("保存模板失败: \(error.localizedDescription)")
            }
        }
    }

    func delete(_ snippet: ClipSnippet) {
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try store.deleteSnippet(id: snippet.id)
                await MainActor.run {
                    self.snippets.removeAll { $0.id == snippet.id }
                }
            } catch {
                AppLog.ui.error("删除模板失败: \(error.localizedDescription)")
            }
        }
    }

    /// 点击模板 → 复制 + 自动粘贴到目标 App
    func paste(_ snippet: ClipSnippet) {
        onPasteRequested?(snippet.content)
    }
}
