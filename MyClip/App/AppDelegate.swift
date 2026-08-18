import AppKit
import SwiftUI
import KeyboardShortcuts
import CoreGraphics
import ApplicationServices

/// 应用代理：状态栏、窗口管理、依赖注入
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {

    /// 单例引用（供 SwiftUI 视图访问）
    static var shared: AppDelegate?

    // MARK: - 依赖（依赖注入，非单例）

    /// permissions 不依赖 store，提前初始化避免启动顺序问题
    private(set) var permissions = PermissionsManager()
    private(set) var store: ClipboardStore!
    private(set) var monitor: ClipboardMonitor!
    private(set) var hotkeyManager: HotkeyManager!
    private(set) var historyVM: HistoryViewModel!
    private(set) var snippetVM: SnippetViewModel!
    private(set) var finderCut: FinderCutManager!

    // MARK: - UI 组件

    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private var snippetPanel: NSPanel!
    private var settingsWindow: NSWindow?
    private var previousApp: NSRunningApplication?

    /// 打开外部窗口（系统设置等）时设为 true，跳过一次失焦自动隐藏
    var suppressAutoHide = false

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        do {
            store = try ClipboardStore()
        } catch {
            AppLog.app.fault("数据库初始化失败: \(error.localizedDescription)")
            fatalError("数据库初始化失败: \(error)")
        }

        monitor = ClipboardMonitor(store: store)
        historyVM = HistoryViewModel(store: store, monitor: monitor)
        snippetVM = SnippetViewModel(store: store)
        hotkeyManager = HotkeyManager()
        finderCut = FinderCutManager()
        permissions.refresh()

        // 启动时按设置清理过期记录
        store.performStartupCleanup()

        setupStatusBar()
        setupPanel()
        setupSnippetPanel()
        setupHotkey()
        // 首次启动需取得"记录剪贴板"同意；拒绝则不启动监控（仍可用 Finder 剪切/热键等其余功能）
        if requestConsentIfNeeded() {
            startMonitoring()
        } else {
            AppLog.app.info("用户未同意记录剪贴板，监控未启动")
        }
        // 启动 Finder 剪切接管（需要 Accessibility 权限）
        // 权限可能尚未授予，监听权限变化自动启动
        startFinderCutWhenPermitted()

        // 右键"复制"：仅隐藏面板，回切焦点
        historyVM.onItemCopied = { [weak self] in
            DispatchQueue.main.async {
                self?.hidePanel()
            }
        }
        // 双击：隐藏面板 + 自动模拟 Cmd+V 粘贴到目标 App
        historyVM.onPasteRequested = { [weak self] in
            DispatchQueue.main.async {
                self?.hidePanelAndPaste()
            }
        }
        // 快捷回复：写入剪贴板 + 隐藏 + 自动粘贴
snippetVM.onPasteRequested = { [weak self] content in
            guard let self = self else { return }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(content, forType: .string)
                // 写完后对齐监控 lastChangeCount，避免误记（替代旧的 suppressNextCapture）
                self.monitor.absorbChangeCount()
                self.hideSnippetPanel()
                self.hidePanelAndPaste()
            }
        }

        historyVM.loadAll()

        AppLog.app.info("Quork 启动完成")
    }

    // MARK: - 首次启动同意

    /// 首次启动请求"记录剪贴板"同意。已同意/已拒绝过则按 UserDefaults 直接返回。
    @discardableResult
    private func requestConsentIfNeeded() -> Bool {
        let key = AppConstants.clipboardConsentKey
        let alreadyGiven = UserDefaults.standard.bool(forKey: key)
        if alreadyGiven { return true }

        let alert = NSAlert()
        alert.messageText = "Quork 想记录你复制的内容"
        alert.informativeText = "Quork 将把你的复制/剪切内容（包括可能的敏感内容）保存到本地历史。\n\n敏感 App（如 1Password、Bitwarden、Enpass、钥匙串）与系统标记的机密内容会被自动跳过，不写入历史。\n\n你随时可以在「设置 → 声音提示」所在的设置页关闭或重新同意。确定开启记录？"
        alert.addButton(withTitle: "开启记录")
        alert.addButton(withTitle: "暂不开启")
        alert.alertStyle = .informational

        let response = alert.runModal()
        let accepted = response == .alertFirstButtonReturn
        UserDefaults.standard.set(accepted, forKey: key)
        return accepted
    }

    func applicationWillTerminate(_ notification: Notification) {
        finderCut?.stop()
        finderCutRetryTimer?.invalidate()
        finderCutRetryTimer = nil
        monitor.stop()
        permissions.stopMonitoring()
    }

    // MARK: - 状态栏

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "doc.on.clipboard",
                accessibilityDescription: "Quork"
            )
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "打开 Quork", action: #selector(togglePanel), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Quork", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc func openSettings() {
        // 打开设置时隐藏主面板（不需要 suppressAutoHide 了，因为主动隐藏）
        if panel.isVisible {
            hidePanel()
        }

        // 已存在则直接激活
        if let window = settingsWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // 创建独立设置窗口
        let hostingView = NSHostingView(
            rootView: SettingsView()
                .environmentObject(permissions)
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Quork 设置"
        window.titlebarAppearsTransparent = false
        window.contentView = hostingView
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        self.settingsWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 主窗口（浮动面板）

    private func setupPanel() {
        let hostingView = NSHostingView(
            rootView: MainWindow(viewModel: historyVM, permissions: permissions)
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

    /// 键盘导航：面板打开时 ↑↓ 选中、←→ 翻页、回车粘贴、Esc 关闭
    private func setupKeyboardMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.panel.isKeyWindow else { return event }

            // ⌘+数字 快速粘贴（⌘1-⌘9 对应 1-9 条，⌘0 对应第 10 条）
            if event.modifierFlags.contains(.command),
               let char = event.characters?.first,
               let num = char.wholeNumberValue,
               (1...9).contains(num) || num == 0 {
                let index = num == 0 ? 9 : num - 1
                if index < self.historyVM.items.count {
                    self.historyVM.copyAndPaste(self.historyVM.items[index])
                }
                return nil
            }

            switch event.keyCode {
            case 125: // ↓
                self.historyVM.selectNext()
                return nil
            case 126: // ↑
                self.historyVM.selectPrev()
                return nil
            case 123, 124: // ← → 翻页
                // 搜索框编辑中（firstResponder 是 field editor 的 NSTextView）时放行，
                // 让 ← → 正常移动文本光标
                if self.panel.firstResponder is NSTextView { return event }
                if event.keyCode == 123 {
                    self.historyVM.prevPage()
                } else {
                    self.historyVM.nextPage()
                }
                return nil
            case 36:  // Return
                self.historyVM.pasteSelected()
                return nil
            case 49:  // Space：预览开关（QuickLook 风格）
                // 搜索框编辑中放行，让空格正常输入
                if self.panel.firstResponder is NSTextView { return event }
                self.historyVM.togglePreview()
                return nil
            case 53:  // Esc：先关预览，再关面板
                if self.historyVM.isPreviewing {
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

    @objc func togglePanel() {
        // 只有"可见且是 key"才算真正打开着；
        // isVisible 但不是 key 的残留状态（激活失败/跨 Space）应重新展示而不是误隐藏
        if panel.isVisible && panel.isKeyWindow {
            hidePanel()
        } else {
            showPanel()
        }
    }

    // MARK: - Snippet 面板

    private func setupSnippetPanel() {
        let hostingView = NSHostingView(
            rootView: SnippetPanel(viewModel: snippetVM)
        )

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 440),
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
        self.snippetPanel = panel
    }

    @objc func toggleSnippetPanel() {
        if snippetPanel.isVisible {
            hideSnippetPanel()
        } else {
            showSnippetPanel()
        }
    }

    func showSnippetPanel() {
        // 两个面板互斥，避免快捷回复面板残留遮挡剪贴板面板
        if panel.isVisible { panel.orderOut(nil) }
        previousApp = NSWorkspace.shared.frontmostApplication
        positionAtMouse(panel: snippetPanel)
        snippetPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        snippetVM.loadAll()
    }

    func hideSnippetPanel() {
        snippetPanel.orderOut(nil)
    }

    func showPanel() {
        // 如果设置窗口还开着，先关掉，避免它抢焦点导致面板立即隐藏
        if let sw = settingsWindow, sw.isVisible {
            sw.orderOut(nil)
        }
        // 两个面板互斥：快捷回复面板可能因失焦未正确关闭而残留
        if snippetPanel.isVisible { snippetPanel.orderOut(nil) }
        previousApp = NSWorkspace.shared.frontmostApplication
        positionAtMouse(panel: panel)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // 每次呼出都是全新会话：清空上次残留的搜索条件和预览
        historyVM.closePreview()
        historyVM.searchText = ""
        historyVM.loadAll()
    }

    func hidePanel() {
        panel.orderOut(nil)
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

    /// 窗口失焦自动隐藏（剪贴板工具典型行为）
    /// 两个面板共用这个 delegate 回调，必须隐藏"失焦的那个"，而不是一律隐藏主面板——
    /// 否则快捷回复面板失焦后永远不会被关闭，一直残留在屏幕上。
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, let window = notification.object as? NSWindow else { return }
            guard !window.isKeyWindow, window.isVisible else { return }
            // 打开外部窗口（系统设置等）时跳过一次
            if self.suppressAutoHide {
                self.suppressAutoHide = false
                return
            }
            if window === self.panel {
                self.hidePanel()
            } else if window === self.snippetPanel {
                self.hideSnippetPanel()
            }
        }
    }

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

    // MARK: - 热键

    private func setupHotkey() {
        hotkeyManager.registerToggle { [weak self] in
            DispatchQueue.main.async { self?.togglePanel() }
        }
        hotkeyManager.registerSnippetToggle { [weak self] in
            DispatchQueue.main.async { self?.toggleSnippetPanel() }
        }
    }

    // MARK: - 监控启动

    private func startMonitoring() {
        monitor.start()
        permissions.startMonitoring()
        // 不自动弹系统授权框，由 MainWindow banner 引导用户主动点击
    }

    /// 权限拿到后自动启动 FinderCut
    private var finderCutRetryTimer: Timer?

    private func startFinderCutWhenPermitted() {
        if finderCut.isRunning { return }
        if AXIsProcessTrusted() {
            finderCut.start()
            finderCutRetryTimer?.invalidate()
            finderCutRetryTimer = nil
            return
        }

        // 首次启动时主动弹一次系统授权引导（不会重复弹）
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options)

        // 轮询，每 3 秒检查一次，拿到权限就启动。
        // Timer 在主 runloop 触发，闭包里 assumeIsolated 让编译器知道此处安全访问 MainActor 成员。
        if finderCutRetryTimer == nil {
            finderCutRetryTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if AXIsProcessTrusted() {
                        self.finderCut.start()
                        self.finderCutRetryTimer?.invalidate()
                        self.finderCutRetryTimer = nil
                        AppLog.app.info("FinderCut 已在权限授予后自动启动")
                    }
                }
            }
        }
    }
}
