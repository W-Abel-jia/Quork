import Foundation

extension HistoryViewModel {
    var undoMessage: String {
        lastDeletedItems.count > 1 ? "已删除 \(lastDeletedItems.count) 条" : "已删除"
    }

    /// 仅复制到剪贴板（右键菜单用）
    func copyToClipboard(_ item: ClipboardItem) {
        pasteboardWriter.write(item) { [weak self] success in
            guard let self, success else { return }
            AppLog.ui.info("已复制到剪贴板: \(item.type.rawValue)")
            self.onItemCopied?()
        }
    }

    /// 复制并自动粘贴到目标 App（双击用）
    func copyAndPaste(_ item: ClipboardItem) {
        pasteboardWriter.write(item) { [weak self] success in
            guard let self, success else { return }
            AppLog.ui.info("已复制并准备粘贴: \(item.type.rawValue)")
            self.onPasteRequested?()
        }
    }

    /// 切换收藏
    func toggleFavorite(_ item: ClipboardItem) {
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try store.toggleFavorite(id: item.id)
                await MainActor.run {
                    self.reloadForFavoriteChange()
                }
            } catch {
                AppLog.ui.error("收藏切换失败: \(error.localizedDescription)")
            }
        }
    }

    /// 删除单条（5s 内可撤销）
    func delete(_ item: ClipboardItem) {
        deleteItems(withIDs: [item.id], fallback: [item])
    }

    /// 批量删除（共用 5s 撤销窗口）
    func deleteItems(withIDs ids: Set<String>, fallback: [ClipboardItem] = []) {
        guard !ids.isEmpty else { return }
        undoTimer?.invalidate()
        let previous = lastDeletedItems
        lastDeletedItems = []
        let store = self.store
        isSelectionMode = false
        selectedIDs = []

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            if !previous.isEmpty {
                store.removeImageFiles(for: previous)
            }
            do {
                var removed = try store.deleteItems(ids: ids)
                if removed.isEmpty && !fallback.isEmpty {
                    removed = fallback
                }
                await MainActor.run {
                    self.applyDeletionResult(removed: removed, ids: ids)
                    self.scheduleUndoCleanup()
                }
            } catch {
                AppLog.ui.error("删除失败: \(error.localizedDescription)")
            }
        }
    }

    func scheduleUndoCleanup() {
        undoTimer?.invalidate()
        let store = self.store
        undoTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.showUndoToast = false
                let deleted = self.lastDeletedItems
                self.lastDeletedItems = []
                if !deleted.isEmpty {
                    Task.detached { store.removeImageFiles(for: deleted) }
                }
            }
        }
    }

    /// 撤销最近一次删除（支持单条与批量）
    func undoDelete() {
        let itemsToRestore = lastDeletedItems
        guard !itemsToRestore.isEmpty else { return }
        undoTimer?.invalidate()
        let store = self.store
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                for item in itemsToRestore {
                    try store.insert(item)
                }
                await MainActor.run {
                    self.lastDeletedItems = []
                    self.showUndoToast = false
                    self.loadAll()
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
                    self.exitSelectionMode()
                    self.currentPage = 0
                    self.reload()
                }
            } catch {
                AppLog.ui.error("清空失败: \(error.localizedDescription)")
            }
        }
    }
}
