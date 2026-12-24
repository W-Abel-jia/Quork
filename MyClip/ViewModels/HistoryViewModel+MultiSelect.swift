import AppKit
import Foundation

extension HistoryViewModel {
    var isCurrentPageAllSelected: Bool {
        !items.isEmpty && items.allSatisfy { selectedIDs.contains($0.id) }
    }

    func enterSelectionMode(anchoring item: ClipboardItem? = nil) {
        if !isSelectionMode { isSelectionMode = true }
        closePreview()
        if let item {
            if !selectedIDs.contains(item.id) { selectedIDs.insert(item.id) }
            if let idx = items.firstIndex(where: { $0.id == item.id }) {
                if selectedIndex != idx { selectedIndex = idx }
                lastClickedIndex = idx
            }
        }
    }

    func exitSelectionMode() {
        guard isSelectionMode || !selectedIDs.isEmpty || lastClickedIndex != nil else { return }
        if isSelectionMode { isSelectionMode = false }
        if !selectedIDs.isEmpty { selectedIDs = [] }
        lastClickedIndex = nil
    }

    /// 行点击：普通点击移动光标；⌘/⇧ 点击或已处于多选态时切换勾选。
    func handleRowTap(_ item: ClipboardItem, index: Int, modifiers: NSEvent.ModifierFlags) {
        guard index < items.count else { return }
        if modifiers.contains(.shift) {
            if !isSelectionMode { isSelectionMode = true }
            let anchor = lastClickedIndex ?? selectedIndex ?? index
            let range = min(anchor, index)...max(anchor, index)
            var updatedIDs = selectedIDs
            for i in range where i < items.count {
                updatedIDs.insert(items[i].id)
            }
            if updatedIDs != selectedIDs { selectedIDs = updatedIDs }
            lastClickedIndex = index
            if selectedIndex != index { selectedIndex = index }
        } else if modifiers.contains(.command) || isSelectionMode {
            if !isSelectionMode { isSelectionMode = true }
            var updatedIDs = selectedIDs
            if updatedIDs.contains(item.id) {
                updatedIDs.remove(item.id)
            } else {
                updatedIDs.insert(item.id)
            }
            if updatedIDs != selectedIDs { selectedIDs = updatedIDs }
            lastClickedIndex = index
            if selectedIndex != index { selectedIndex = index }
        } else {
            if selectedIndex != index { selectedIndex = index }
            lastClickedIndex = index
        }
    }

    func toggleSelection(_ item: ClipboardItem) {
        if !isSelectionMode { isSelectionMode = true }
        var updatedIDs = selectedIDs
        if updatedIDs.contains(item.id) {
            updatedIDs.remove(item.id)
        } else {
            updatedIDs.insert(item.id)
        }
        if updatedIDs != selectedIDs { selectedIDs = updatedIDs }
    }

    func toggleSelectAllOnPage() {
        if isCurrentPageAllSelected {
            var updatedIDs = selectedIDs
            for item in items { updatedIDs.remove(item.id) }
            if updatedIDs != selectedIDs { selectedIDs = updatedIDs }
        } else {
            if !isSelectionMode { isSelectionMode = true }
            var updatedIDs = selectedIDs
            for item in items { updatedIDs.insert(item.id) }
            if updatedIDs != selectedIDs { selectedIDs = updatedIDs }
        }
    }

    func batchToggleFavorite() {
        let ids = selectedIDs
        guard !ids.isEmpty else { return }
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let selectedItems = try store.loadFullItems(ids: ids)
                let allFavorite = !selectedItems.isEmpty && selectedItems.allSatisfy(\.isFavorite)
                try store.setFavorite(ids: ids, isFavorite: !allFavorite)
                await MainActor.run {
                    self.exitSelectionMode()
                    self.showNotice(allFavorite ? "已取消收藏 \(selectedItems.count) 条" : "已收藏 \(selectedItems.count) 条")
                    self.reloadForFavoriteChange()
                }
            } catch {
                AppLog.ui.error("批量收藏失败: \(error.localizedDescription)")
                await MainActor.run { self.showNotice("批量收藏失败") }
            }
        }
    }

    func batchDelete() {
        deleteItems(withIDs: selectedIDs)
    }

    /// 多选文本按时间从早到晚合并为一段纯文本
    nonisolated static func makeMergedText(from items: [ClipboardItem], separator: String) -> (text: String, count: Int)? {
        let texts = items
            .filter(\.isTextual)
            .sorted { $0.timestamp < $1.timestamp }
            .map(\.content)
            .filter { !$0.isEmpty }
        guard !texts.isEmpty else { return nil }
        return (texts.joined(separator: separator), texts.count)
    }

    func mergeSelectedText(paste: Bool) {
        let ids = selectedIDs
        guard ids.count >= 2 else {
            showNotice("请至少选择 2 条文本记录")
            return
        }
        let store = self.store
        let writer = self.pasteboardWriter
        let separator = UserDefaults.standard.string(forKey: AppConstants.mergeSeparatorKey)
            ?? AppConstants.defaultMergeSeparator
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let selectedItems = try store.loadFullItems(ids: ids)
                guard let merged = Self.makeMergedText(from: selectedItems, separator: separator),
                      merged.count >= 2 else {
                    await MainActor.run { self.showNotice("所选内容中可合并的文本不足 2 条") }
                    return
                }
                writer.writePlainText(merged.text) { [weak self] success in
                    guard let self, success else { return }
                    self.exitSelectionMode()
                    if paste {
                        self.onPasteRequested?()
                    } else {
                        self.showNotice("已合并复制 \(merged.count) 段文本")
                    }
                }
            } catch {
                AppLog.ui.error("合并所选文本失败: \(error.localizedDescription)")
                await MainActor.run { self.showNotice("合并失败，请重试") }
            }
        }
    }

    // MARK: - 实时连续复制合并控制

    func toggleMergeMode() {
        onToggleMergeMode?()
    }

    func resetMergeBuffer() {
        onResetMergeBuffer?()
    }

    func exportSelected() {
        guard !selectedIDs.isEmpty else { return }
        onExportSelected?(selectedIDs)
    }
}
