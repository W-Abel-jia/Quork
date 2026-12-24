import AppKit
import SwiftUI
import KeyboardShortcuts
import CoreGraphics
import ApplicationServices
import Sparkle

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
    private(set) var statsVM: StatsViewModel!
    private(set) var backupVM: BackupViewModel!
    private(set) var finderCut: FinderCutManager!

    // MARK: - UI 组件

    private var statusItem: NSStatusItem!
    private var mergeMenuItem: NSMenuItem?
    /// Sparkle 自动更新控制器（菜单"检查更新"和设置页按钮都走它）
    private var updaterController: SPUStandardUpdaterController!
    // panel / settingsWindow / previousApp 供 AppDelegate+Panel.swift / +Keyboard.swift
    // 扩展访问（private 是文件级作用域，跨文件扩展需 internal）
    var panel: NSPanel!
    var settingsWindow: NSWindow?
    var previousApp: NSRunningApplication?

    /// 打开外部窗口（系统设置等）时设为 true，跳过一次失焦自动隐藏
    var suppressAutoHide = false

    /// 面板最近一次弹出的时间：弹出后极短时间内的失焦不算"用户切走"，
    /// 用于防止密码框/安全输入等场景把刚显示的面板立刻收掉
    var panelShownAt: Date = .distantPast

    /// 截图取景模式（QUORK_DEMO_PANEL）：面板不因失焦自动隐藏，方便抓图
    var isDemoMode = false

    /// 失焦自动隐藏的延迟任务（可取消，焦点争夺场景防堆积）
    var autoHideWorkItem: DispatchWorkItem?

    // MARK: - 生命周期

    /// 数据库降级原因（nil = 正常）。供设置页/横幅展示
    private(set) var storeDegradationReason: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // 截图取景模式：面板不自动隐藏、不启动剪贴板监控（免得把当前剪贴板写进示例库）
        isDemoMode = ProcessInfo.processInfo.environment["QUORK_DEMO_PANEL"] != nil
        do {
            store = try ClipboardStore()
        } catch {
            // 不 fatalError：降级到内存库，本次会话功能可用但历史不落盘，
            // 用户起码还能用 Finder 剪切/快捷回复，并被明确告知发生了什么
            AppLog.app.fault("数据库初始化失败，进入降级模式: \(error.localizedDescription)")
            store = ClipboardStore.makeDegradedStore()
            storeDegradationReason = error.localizedDescription
        }

        monitor = ClipboardMonitor(store: store)
        historyVM = HistoryViewModel(store: store, monitor: monitor)
        snippetVM = SnippetViewModel(store: store)
        statsVM = StatsViewModel(store: store)
        backupVM = BackupViewModel(store: store)
        hotkeyManager = HotkeyManager()
        finderCut = FinderCutManager()
        // Sparkle：startingUpdater 开启后台定期检查（默认每天一次）
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        permissions.refresh()

        // 启动时按设置清理过期记录
        store.performStartupCleanup()
        // 运行期维护（每 6h / 每 1000 次插入）：菜单栏应用常年不重启，
        // 清理回收只在启动跑一次会让库随时间缓慢膨胀
        store.startPeriodicMaintenance()

        setupStatusBar()
        setupPanel()
        setupHotkey()

        // 数据库降级：启动完成后弹窗告知（runModal 会阻塞，放在 UI 就绪之后）
        if let reason = storeDegradationReason {
            showStoreDegradedAlert(reason: reason)
        }

        // 首次启动需取得"记录剪贴板"同意；拒绝则不启动监控（仍可用 Finder 剪切/热键等其余功能）
        if requestConsentIfNeeded() && !isDemoMode {
            startMonitoring()
        } else {
            AppLog.app.info("未启动剪贴板监控（未同意或处于截图模式）")
        }
        // 启动 Finder 剪切接管（需要 Accessibility 权限）
        // 权限可能尚未授予，监听权限变化自动启动
        startFinderCutWhenPermitted()

        // 安装/覆盖更新后若旧授权记录已失效：自动清旧记录并弹唯一一次系统申请。
        // 延迟到首屏/首次同意弹窗之后再跑，避免启动时多个窗口叠在一起。
        if !isDemoMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.permissions.autoRepairStaleGrantIfNeeded { _ in }
            }
        }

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
        historyVM.onToggleMergeMode = { [weak self] in
            self?.monitor.toggleMergeMode()
        }
        historyVM.onResetMergeBuffer = { [weak self] in
            self?.monitor.resetMergeBuffer()
        }
        historyVM.onExportSelected = { [weak self] ids in
            guard let self else { return }
            self.backupVM.exportItems(ids: ids, anchorWindow: self.panel) { [weak self] message in
                self?.historyVM.showNotice(message)
            }
        }
        backupVM.onHistoryImported = { [weak self] in
            self?.historyVM.loadAll()
            self?.snippetVM.loadAll()
        }
        // 快捷回复：写入剪贴板 + 隐藏 + 自动粘贴
        snippetVM.onPasteRequested = { [weak self] content in
            guard let self = self else { return }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(content, forType: .string)
                // 写完后对齐监控 lastChangeCount，避免误记（替代旧的 suppressNextCapture）
                self.monitor.absorbChangeCount()
                self.hidePanelAndPaste()
            }
        }

        historyVM.loadAll()

        // 常驻诊断：内存 footprint 周期上报 + 主线程看门狗，
        // 给"用久了变卡"留现场线索（截图模式不启动，保持日志干净）
        if !isDemoMode {
            RuntimeDiagnostics.start()
        }

        AppLog.app.info("Quork 启动完成")

        presentDemoStateIfRequested()
    }

    /// 官网/文档截图用的取景钩子：只在设置了 QUORK_DEMO_PANEL 环境变量时生效，
    /// 让 scripts/capture_screenshots.sh 能重复截出同样构图的图，不必手工摆窗口。
    /// 取值 history / snippets / preview / settings。
    private func presentDemoStateIfRequested() {
        guard let mode = ProcessInfo.processInfo.environment["QUORK_DEMO_PANEL"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            switch mode {
            case "settings":
                self.openSettings()
            case "snippets":
                self.showPanel(tab: .snippets)
            case "stats":
                self.showPanel(tab: .stats)
            case "preview":
                self.showPanel(tab: .history)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.historyVM.selectedIndex = 0
                    self.historyVM.togglePreview()
                }
            default:
                self.showPanel(tab: .history)
            }
            // 截图要构图稳定：把窗口放到主屏幕中央，而不是跟着鼠标
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let screen = NSScreen.main else { return }
                for window in [self.panel as NSWindow?, self.settingsWindow].compactMap({ $0 })
                where window.isVisible {
                    let size = window.frame.size
                    window.setFrameOrigin(NSPoint(
                        x: screen.frame.midX - size.width / 2,
                        y: screen.frame.midY - size.height / 2))
                }
            }
        }
    }

    // MARK: - 首次启动同意

    /// LSUIElement 下 runModal 弹窗可能藏在其他 App 窗口后面：
    /// 先激活自己再把弹窗层级提到 modalPanel，保证用户看得见
    private func runModalForLSUIElement(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .modalPanel
        return alert.runModal()
    }

    /// 数据库初始化失败（已降级内存库）的告知弹窗
    private func showStoreDegradedAlert(reason: String) {
        let alert = NSAlert()
        alert.messageText = "历史数据库无法打开"
        alert.informativeText = """
        错误信息：\(reason)

        Quork 已进入临时模式：本次会话的复制记录、快捷回复都能正常使用，但不会保存到磁盘，重启后丢失。

        请重启 App 重试。若反复出现，数据库文件可能已损坏（位于 ~/Library/Application Support/MyClip/），可将其移走后重启。
        """
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "退出")
        alert.alertStyle = .critical

        let response = runModalForLSUIElement(alert)
        if response == .alertSecondButtonReturn {
            NSApp.terminate(nil)
        }
    }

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

        let response = runModalForLSUIElement(alert)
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
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            // 品牌 Q 标识（矢量 PDF 模板图，自动适配深浅色菜单栏与选中高亮）
            if let icon = NSImage(named: "MenuBarIcon") {
                icon.size = NSSize(width: 18, height: 18)
                icon.isTemplate = true
                icon.accessibilityDescription = "Quork"
                button.image = icon
            } else {
                button.image = NSImage(
                    systemSymbolName: "q.circle",
                    accessibilityDescription: "Quork"
                )
                button.image?.isTemplate = true
            }
            button.imagePosition = .imageOnly
        }

        let menu = NSMenu()
        menu.delegate = self
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        func menuIcon(_ name: String) -> NSImage? {
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            image?.isTemplate = true
            return image
        }
        func applyMenuIcon(_ item: NSMenuItem, _ name: String) {
            item.image = menuIcon(name)
            // macOS 27+ 默认自动隐藏菜单项图标，需显式声明 .visible 才显示
            if #available(macOS 27.0, *) {
                item.preferredImageVisibility = .visible
            }
        }
        func makeItem(_ title: String, action: Selector?, key: String = "", icon: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            applyMenuIcon(item, icon)
            return item
        }
        menu.addItem(makeItem("打开 Quork", action: #selector(togglePanelAction), icon: "macwindow"))
        menu.addItem(makeItem("复制统计", action: #selector(openStatsAction), icon: "chart.bar"))
        menu.addItem(.separator())
        let mergeItem = makeItem("开启连续复制合并", action: #selector(toggleMergeModeAction), icon: "arrow.triangle.merge")
        menu.addItem(mergeItem)
        self.mergeMenuItem = mergeItem
        menu.addItem(.separator())
        menu.addItem(makeItem("检查更新…", action: #selector(checkForUpdates), icon: "arrow.triangle.2.circlepath"))
        menu.addItem(makeItem("设置…", action: #selector(openSettings), key: ",", icon: "gearshape"))
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 Quork", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        applyMenuIcon(quitItem, "power")
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    @objc func checkForUpdates() {
        updaterController.checkForUpdates(nil)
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
                .environmentObject(backupVM)
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 580),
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

    // MARK: - 热键

    private func setupHotkey() {
        hotkeyManager.registerToggle { [weak self] in
            DispatchQueue.main.async { self?.togglePanel(tab: .history) }
        }
        // 快捷回复热键：打开主面板并切到快捷回复 Tab（独立面板已并入主面板）
        hotkeyManager.registerSnippetToggle { [weak self] in
            DispatchQueue.main.async { self?.togglePanel(tab: .snippets) }
        }
        hotkeyManager.registerMergeToggle { [weak self] in
            DispatchQueue.main.async { self?.monitor.toggleMergeMode() }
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
    private var finderCutRetryCount = 0

    private func startFinderCutWhenPermitted() {
        if finderCut.isRunning { return }
        if AXIsProcessTrusted() {
            finderCut.start()
            finderCutRetryTimer?.invalidate()
            finderCutRetryTimer = nil
            return
        }

        // 启动时不自动弹系统授权框（避免首次启动连弹多个窗口），由用户点「去授权」触发。
        // 未授权期间按 5s 间隔轻量检测（纯本地系统调用），授权成功即停并启动 FinderCut。
        finderCutRetryCount = 0
        scheduleFinderCutRetry(interval: 5.0)
    }

    private func scheduleFinderCutRetry(interval: TimeInterval) {
        finderCutRetryTimer?.invalidate()
        finderCutRetryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AXIsProcessTrusted() {
                    self.finderCut.start()
                    self.finderCutRetryTimer = nil
                    AppLog.app.info("FinderCut 已在权限授予后自动启动")
                } else {
                    self.finderCutRetryCount += 1
                    self.scheduleFinderCutRetry(interval: 5.0)
                }
            }
        }
    }
}

// MARK: - NSMenuDelegate

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        guard let mergeItem = mergeMenuItem,
              menu.items.contains(where: { $0 === mergeItem }),
              let monitor else { return }
        let snapshot = monitor.mergeCopySnapshot()
        mergeItem.state = snapshot.isActive ? .on : .off
        mergeItem.title = snapshot.isActive
            ? "完成连续复制合并（已拼接 \(snapshot.mergedCount) 段）"
            : "开启连续复制合并（⌘⇧M）"
    }
}
