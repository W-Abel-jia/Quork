import AppKit
import SwiftUI

/// AppDelegate 面板管理：主面板的创建、显隐、定位、失焦隐藏与自动粘贴。
/// （从 AppDelegate.swift 拆出，控制单文件行数）
@MainActor
extension AppDelegate {

    // MARK: - 面板创建

    func setupPanel() {
        let hostingView = NSHostingView(
            rootView: MainWindow(
                viewModel: historyVM,
                snippetVM: snippetVM,
                statsVM: statsVM,
                permissions: permissions
            )
        )

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
            styleMask: [.titled, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = hostingView
        panel.delegate = self
        self.panel = panel
        setupKeyboardMonitor()
    }

    // MARK: - 显隐

    /// 状态栏菜单入口（#selector 需要无歧义的 @objc 方法名；
    /// 在扩展文件里不能标 private——主文件 setupStatusBar 要用它做 selector）
    @objc func togglePanelAction() {
        togglePanel(tab: .history)
    }

    @objc func openStatsAction() {
        togglePanel(tab: .stats)
    }

    @objc func toggleMergeModeAction() {
        monitor.toggleMergeMode()
    }

    /// 切换面板显隐；指定目标 Tab。
    /// 面板已在目标 Tab 打开时才视为"再按一次关闭"；面板打开但在另一个 Tab 时
    /// 切换 Tab 而不是关面板（两个热键来回按 = 在两个 Tab 间切换）。
    func togglePanel(tab: PanelTab) {
        // 安全输入模式下面板拿不到 key window，不能用 isKeyWindow 判断"已打开"，
        // 否则再按热键只会反复重新弹出，永远关不掉
        let isOpen = panel.isVisible && (panel.isKeyWindow || SecureInput.isEnabled)
        if isOpen && historyVM.activeTab == tab {
            hidePanel()
        } else {
            showPanel(tab: tab)
        }
    }

    func showPanel(tab: PanelTab = .history) {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        // 如果设置窗口还开着，先关掉，避免它抢焦点导致面板立即隐藏
        if let sw = settingsWindow, sw.isVisible {
            sw.orderOut(nil)
        }
        previousApp = NSWorkspace.shared.frontmostApplication
        positionAtMouse(panel: panel)
        panelShownAt = Date()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // 面板复用，field editor 的 firstResponder 会跨显隐保留；弹出时清掉，
        // 否则搜索框长期持有焦点，← → 会被光标移动守卫放行（见 +Keyboard）
        panel.makeFirstResponder(nil)
        // 安全输入模式（密码框/API Key 输入框）下系统不把键盘焦点交给我们，
        // makeKeyAndOrderFront 可能不生效——兜底强制显示，至少让用户能用鼠标选
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        let secureInput = SecureInput.isEnabled
        historyVM.isSecureInputActive = secureInput
        if secureInput {
            AppLog.app.info("呼出面板时处于安全输入模式：合成 ⌘V 会被系统丢弃，已提示手动粘贴")
        }
        // 每次呼出都是全新会话：切到目标 Tab，清空上次残留的搜索/收藏筛选和预览。
        // 重置走"静默"通道（抑制 sink 级联），数据没变则整体跳过 reload——
        // 旧实现一次呼出最多触发 3 次全量查询 + 3 次列表重建
        historyVM.activeTab = tab
        historyVM.closePreview()
        historyVM.exitSelectionMode()
        historyVM.performSilentReset {
            if !historyVM.searchText.isEmpty { historyVM.searchText = "" }
            if historyVM.showFavoritesOnly { historyVM.showFavoritesOnly = false }
        }
        historyVM.loadIfDataChanged()
        if tab == .snippets {
            snippetVM.performSilentReset {
                if !snippetVM.searchText.isEmpty { snippetVM.searchText = "" }
            }
            snippetVM.loadIfDataChanged()
        } else if tab == .stats {
            statsVM.loadIfNeeded()
        }
    }

    func hidePanel() {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        historyVM.isSecureInputActive = false
        // 强制让 Quork 不再 active，把焦点交还给呼出前的 App
        NSApp.deactivate()
        activatePreviousApp()
    }

    /// 隐藏面板后自动模拟 Cmd+V 粘贴到目标 App
    func hidePanelAndPaste() {
        let target = previousApp
        let targetPID = target?.processIdentifier

        panel.orderOut(nil)
        NSApp.deactivate()
        activatePreviousApp()

        // 延迟等 App A 完全获得焦点，再模拟 Cmd+V
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            let front = NSWorkspace.shared.frontmostApplication
            AppLog.app.debug("焦点确认: 当前=\(front?.localizedName ?? "?") 目标=\(target?.localizedName ?? "?")")
            self?.simulatePaste(targetPID: targetPID)
        }
    }

    /// 窗口失焦自动隐藏（剪贴板工具典型行为）
    func windowDidResignKey(_ notification: Notification) {
        autoHideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let window = notification.object as? NSWindow else { return }
            guard window === self.panel else { return }
            guard !window.isKeyWindow, window.isVisible else { return }
            // 截图取景模式：面板要一直留在屏幕上等 screencapture 抓
            if self.isDemoMode { return }
            // 面板上挂着 sheet（如"添加模板"）时，key window 是 sheet 而不是面板——
            // 这属于面板自己的编辑流程，不能当作失焦隐藏，否则面板连 sheet 一起消失
            if window.attachedSheet != nil { return }
            // 刚弹出的极短时间内不隐藏：密码框等场景对方会立刻把焦点抢回去，
            // 旧逻辑于是把刚显示的面板 orderOut，表象就是"面板弹不出来"
            if Date().timeIntervalSince(self.panelShownAt) < 0.6 { return }
            // 安全输入模式下面板永远拿不到 key window，失焦隐藏会让它完全无法使用；
            // 此时只保留 Esc / 热键 / 选中条目这些显式关闭路径
            if SecureInput.isEnabled { return }
            // 打开外部窗口（系统设置等）时跳过一次
            if self.suppressAutoHide {
                self.suppressAutoHide = false
                return
            }
            self.hidePanel()
        }
        autoHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    // MARK: - 定位

    /// 面板定位在鼠标光标附近（优先上方，放不下则下方）
    /// 必须用"鼠标所在的屏幕"做边界收敛——NSScreen.main 是 key window 所在屏，
    /// 多屏/部分应用前台时会把面板收敛到另一台显示器的坐标外，表现为"面板弹不出来"。
    private func positionAtMouse(panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
        guard let screen = mouseScreen ?? NSScreen.main else { return }
        let panelSize = panel.frame.size

        var x = mouse.x - panelSize.width / 2
        // 默认放鼠标上方 8px
        var y = mouse.y - 8 - panelSize.height

        // 水平边界
        if x < screen.visibleFrame.minX { x = screen.visibleFrame.minX }
        if x + panelSize.width > screen.visibleFrame.maxX {
            x = screen.visibleFrame.maxX - panelSize.width
        }
        // 上方放不下则放下方
        if y < screen.visibleFrame.minY {
            y = mouse.y + 8
        }

        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - 焦点与模拟粘贴

    /// 激活之前的 App（兼容 macOS 13/14+）
    private func activatePreviousApp() {
        guard let app = previousApp else { return }
        if #available(macOS 14.0, *) {
            app.activate(options: .activateAllWindows)
        } else {
            app.activate()
        }
        previousApp = nil
    }

    /// 用 CGEvent 模拟 Cmd+V，直接 post 到目标进程 PID
    private func simulatePaste(targetPID: pid_t?) {
        // 安全输入模式下系统拒绝向密码类输入框投递合成按键，post 出去只会被丢弃。
        // 内容已经写进剪贴板了，提示用户手动 ⌘V 比静默失败好。
        if SecureInput.isEnabled {
            AppLog.app.warning("安全输入模式：系统禁止投递合成按键，已跳过自动粘贴（内容在剪贴板，可手动 ⌘V）")
            return
        }

        // 权限检查
        let trusted = AXIsProcessTrusted()
        AppLog.app.debug("辅助功能权限: \(trusted ? "已授权" : "未授权")")
        guard trusted else {
            AppLog.app.error("缺少辅助功能权限，无法模拟按键。请在系统设置中授权 Quork")
            return
        }

        let source = CGEventSource(stateID: .combinedSessionState)
        guard let source = source else {
            AppLog.app.error("无法创建 CGEventSource")
            return
        }

        // virtualKey 0x09 = V
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        keyDown?.flags = .maskCommand

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        keyUp?.flags = .maskCommand

        if let pid = targetPID {
            // 直接发给目标进程，不依赖当前焦点
            keyDown?.postToPid(pid)
            // keyDown 和 keyUp 之间加 20ms 间隔
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                keyUp?.postToPid(pid)
            }
            AppLog.app.debug("已通过 PID=\(pid) 发送 Cmd+V")
        } else {
            keyDown?.post(tap: .cghidEventTap)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                keyUp?.post(tap: .cghidEventTap)
            }
            AppLog.app.debug("已通过 HID 发送 Cmd+V")
        }
    }
}
