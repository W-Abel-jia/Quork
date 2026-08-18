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

    /// 粘贴回调：传入 snippet.content，由 AppDelegate 执行写入剪贴板 + 自动粘贴
    var onPasteRequested: ((String) -> Void)?

    init(store: ClipboardStore) {
        self.store = store
        $searchText
            .removeDuplicates()
            .debounce(for: .seconds(AppConstants.searchDebounce), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.filterSnippets() }
            .store(in: &cancellables)
    }

    func loadAll() {
        // detached：普通 Task 会继承 @MainActor，GRDB 查询会同步跑主线程
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try store.loadSnippets()
                await MainActor.run {
                    self.snippets = result
                    self.selectedIndex = result.isEmpty ? nil : 0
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