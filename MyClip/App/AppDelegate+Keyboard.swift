import AppKit

/// AppDelegate 键盘监控：面板内的键盘导航与快捷键分发。
/// （从 AppDelegate.swift 拆出，控制单文件行数）
@MainActor
extension AppDelegate {

    /// 键盘导航：面板打开时 ↑↓ 选中、←→ 翻页、回车粘贴、Esc 分层关闭。
    func setupKeyboardMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.panel.isKeyWindow else { return event }

            switch self.historyVM.activeTab {
            case .stats:
                if event.keyCode == 53 { // Esc
                    self.hidePanel()
                    return nil
                }
                return event
            case .snippets:
                return self.handleSnippetsKey(event)
            case .history:
                return self.handleHistoryKey(event)
            }
        }
    }

    private func handleSnippetsKey(_ event: NSEvent) -> NSEvent? {
        if event.modifierFlags.contains(.command),
           let char = event.characters?.first,
           let num = char.wholeNumberValue,
           (1...9).contains(num) || num == 0 {
            let index = num == 0 ? 9 : num - 1
            if index < snippetVM.snippets.count {
                snippetVM.paste(snippetVM.snippets[index])
            }
            return nil
        }
        switch event.keyCode {
        case 125: snippetVM.selectNext(); return nil
        case 126: snippetVM.selectPrev(); return nil
        case 36: snippetVM.pasteSelected(); return nil
        case 53: hidePanel(); return nil
        default: return event
        }
    }

    private func handleHistoryKey(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags
        let inSelectionMode = historyVM.isSelectionMode
        let caretEditing = panel.firstResponder is NSTextView
            && !historyVM.searchText.isEmpty

        // ⌘A：进入多选并全选/取消全选本页（搜索框输入文字时让位给文本全选）
        if event.keyCode == 0, flags.contains(.command), !caretEditing {
            historyVM.toggleSelectAllOnPage()
            return nil
        }

        // ⌘+数字 快速粘贴（多选模式下不触发单条粘贴）
        if !inSelectionMode,
           flags.contains(.command),
               let char = event.characters?.first,
               let num = char.wholeNumberValue,
               (1...9).contains(num) || num == 0 {
                let index = num == 0 ? 9 : num - 1
                if index < historyVM.items.count {
                    historyVM.copyAndPaste(historyVM.items[index])
                }
                return nil
            }

        switch event.keyCode {
        case 125: // ↓（按住 ⇧ 扩展多选）
            historyVM.selectNext(extendingSelection: flags.contains(.shift))
            return nil
        case 126: // ↑
            historyVM.selectPrev(extendingSelection: flags.contains(.shift))
            return nil
        case 123, 124: // ← → 翻页
            if caretEditing { return event }
            if event.keyCode == 123 {
                historyVM.prevPage()
            } else {
                historyVM.nextPage()
            }
            return nil
        case 36: // Return
            if inSelectionMode {
                historyVM.mergeSelectedText(paste: true)
            } else {
                historyVM.pasteSelected()
            }
            return nil
        case 49: // Space
            if panel.firstResponder is NSTextView { return event }
            if inSelectionMode {
                if let idx = historyVM.selectedIndex, idx < historyVM.items.count {
                    historyVM.toggleSelection(historyVM.items[idx])
                }
            } else {
                historyVM.togglePreview()
            }
            return nil
        case 53: // Esc：预览 → 多选 → 面板 逐层关闭
            if historyVM.isPreviewing {
                historyVM.closePreview()
            } else if inSelectionMode {
                historyVM.exitSelectionMode()
                } else {
                hidePanel()
            }
            return nil
        default:
            return event
        }
    }
}
