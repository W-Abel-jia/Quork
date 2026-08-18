import AppKit

/// AppDelegate 键盘监控：面板内的键盘导航与快捷键分发。
/// （从 AppDelegate.swift 拆出，控制单文件行数）
@MainActor
extension AppDelegate {

    /// 键盘导航：面板打开时 ↑↓ 选中、←→ 翻页、回车粘贴、Esc 关闭。
    /// 历史 Tab 与快捷回复 Tab 分别分发到对应 ViewModel。
    func setupKeyboardMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.panel.isKeyWindow else { return event }

            let inSnippetsTab = self.historyVM.activeTab == .snippets

            // ⌘+数字 快速粘贴（⌘1-⌘9 对应 1-9 条，⌘0 对应第 10 条）
            if event.modifierFlags.contains(.command),
               let char = event.characters?.first,
               let num = char.wholeNumberValue,
               (1...9).contains(num) || num == 0 {
                let index = num == 0 ? 9 : num - 1
                if inSnippetsTab {
                    if index < self.snippetVM.snippets.count {
                        self.snippetVM.paste(self.snippetVM.snippets[index])
                    }
                } else if index < self.historyVM.items.count {
                    self.historyVM.copyAndPaste(self.historyVM.items[index])
                }
                return nil
            }

            switch event.keyCode {
            case 125: // ↓
                inSnippetsTab ? self.snippetVM.selectNext() : self.historyVM.selectNext()
                return nil
            case 126: // ↑
                inSnippetsTab ? self.snippetVM.selectPrev() : self.historyVM.selectPrev()
                return nil
            case 123, 124: // ← → 翻页（仅历史 Tab 有分页）
                // 搜索框编辑中（firstResponder 是 field editor 的 NSTextView）时放行，
                // 让 ← → 正常移动文本光标
                if self.panel.firstResponder is NSTextView { return event }
                if inSnippetsTab { return event }
                if event.keyCode == 123 {
                    self.historyVM.prevPage()
                } else {
                    self.historyVM.nextPage()
                }
                return nil
            case 36:  // Return
                inSnippetsTab ? self.snippetVM.pasteSelected() : self.historyVM.pasteSelected()
                return nil
            case 49:  // Space：预览开关（仅历史 Tab；QuickLook 风格）
                if inSnippetsTab { return event }
                // 搜索框编辑中放行，让空格正常输入
                if self.panel.firstResponder is NSTextView { return event }
                self.historyVM.togglePreview()
                return nil
            case 53:  // Esc：先关预览，再关面板
                if !inSnippetsTab, self.historyVM.isPreviewing {
                    self.historyVM.closePreview()
                } else {
                    self.hidePanel()
                }
                return nil
            default:
                return event
            }
        }
    }
}
