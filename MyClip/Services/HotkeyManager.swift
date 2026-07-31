import AppKit
import KeyboardShortcuts

/// 定义应用支持的快捷键
extension KeyboardShortcuts.Name {
    static let toggleMainWindow = Self(
        AppConstants.toggleHotkeyName,
        default: .init(.v, modifiers: [.command, .shift])
    )

    static let toggleSnippetPanel = Self(
        "toggleSnippetPanel",
        default: .init(.r, modifiers: [.command, .shift])
    )
}

/// 全局热键管理（基于 KeyboardShortcuts 库）
final class HotkeyManager {
    typealias ToggleHandler = () -> Void

    private var mainToggleHandler: ToggleHandler?
    private var snippetToggleHandler: ToggleHandler?

    init() {}

    /// 注册 ⌘⇧V 呼出主窗口
    func registerToggle(handler: @escaping ToggleHandler) {
        self.mainToggleHandler = handler
        KeyboardShortcuts.onKeyUp(for: .toggleMainWindow) { [weak self] in
            self?.mainToggleHandler?()
        }
        AppLog.hotkey.info("已注册主窗口热键 ⌘⇧V")
    }

    /// 注册 ⌘⇧R 呼出快捷回复面板
    func registerSnippetToggle(handler: @escaping ToggleHandler) {
        self.snippetToggleHandler = handler
        KeyboardShortcuts.onKeyUp(for: .toggleSnippetPanel) { [weak self] in
            self?.snippetToggleHandler?()
        }
        AppLog.hotkey.info("已注册快捷回复热键 ⌘⇧R")
    }
}